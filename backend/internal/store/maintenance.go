package store

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

// Database upkeep that must not run inside a migration: work proportional to the size of
// big tables, done in small steps that can stop at any point and resume later
// (pipeline.RunMaintenance runs it hourly; `stctl maintenance` runs it to the end).

// PartitionIndex is an index of one partition that BuildPartitionIndexes created.
type PartitionIndex struct {
	Parent, Partition, Index string
}

// BuildPartitionIndexes completes partitioned indexes that were created ON ONLY the
// parent (a partitioned table cannot be indexed CONCURRENTLY): for each partition that
// lacks its copy, the copy is built CONCURRENTLY (no write is blocked) and attached.
// Once every partition has one, Postgres marks the parent index valid. Partitions
// created after the parent index get their copy automatically. Idempotent; an index left
// INVALID by an interrupted build is dropped and built again.
func (s *Store) BuildPartitionIndexes(ctx context.Context, onBuilt func(PartitionIndex)) error {
	rows, err := s.Pool.Query(ctx, `
		SELECT pc.relname, part.relname, pg_get_indexdef(pi.indexrelid), pi.indisunique
		FROM pg_index pi
		JOIN pg_class pc ON pc.oid = pi.indexrelid AND pc.relkind = 'I'
		JOIN pg_inherits h ON h.inhparent = pi.indrelid
		JOIN pg_class part ON part.oid = h.inhrelid AND part.relkind = 'r'
		WHERE NOT pi.indisvalid AND pc.relnamespace = current_schema()::regnamespace
		  AND NOT EXISTS (SELECT 1 FROM pg_inherits hi JOIN pg_index ci ON ci.indexrelid = hi.inhrelid
		                  WHERE hi.inhparent = pi.indexrelid AND ci.indrelid = part.oid)
		ORDER BY 1, 2`)
	if err != nil {
		return err
	}
	type todo struct {
		parent, partition, def string
		unique                 bool
	}
	list, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (todo, error) {
		var t todo
		err := r.Scan(&t.parent, &t.partition, &t.def, &t.unique)
		return t, err
	})
	if err != nil {
		return err
	}
	for _, t := range list {
		// "CREATE INDEX name ON ONLY public.events USING btree (...) WHERE (...)": the
		// method, columns and predicate are everything after " USING ".
		i := strings.Index(t.def, " USING ")
		if i < 0 {
			return fmt.Errorf("partition index %s: unexpected definition %q", t.parent, t.def)
		}
		name := partitionIndexName(t.parent, t.partition)
		var valid *bool
		err := s.Pool.QueryRow(ctx, `
			SELECT i.indisvalid FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
			WHERE c.relname = $1 AND c.relnamespace = current_schema()::regnamespace`, name).Scan(&valid)
		if err != nil && !errors.Is(err, pgx.ErrNoRows) {
			return err
		}
		idx, part := pgx.Identifier{name}.Sanitize(), pgx.Identifier{t.partition}.Sanitize()
		if valid != nil && !*valid {
			if _, err := s.Pool.Exec(ctx, `DROP INDEX CONCURRENTLY IF EXISTS `+idx); err != nil {
				return err
			}
		}
		create := "CREATE INDEX"
		if t.unique {
			create = "CREATE UNIQUE INDEX"
		}
		if _, err := s.Pool.Exec(ctx, create+` CONCURRENTLY IF NOT EXISTS `+idx+` ON `+part+t.def[i:]); err != nil {
			return fmt.Errorf("index partition %s: %w", t.partition, err)
		}
		if _, err := s.Pool.Exec(ctx, `ALTER INDEX `+pgx.Identifier{t.parent}.Sanitize()+` ATTACH PARTITION `+idx); err != nil {
			return fmt.Errorf("attach %s: %w", name, err)
		}
		if onBuilt != nil {
			onBuilt(PartitionIndex{Parent: t.parent, Partition: t.partition, Index: name})
		}
	}
	return nil
}

// partitionIndexName names a partition's copy of a parent index the way Postgres names
// copies it makes itself: events_user_clip_view_idx on events_2026_12 becomes
// events_2026_12_user_clip_view_idx (cut to the 63-byte identifier limit).
func partitionIndexName(parent, partition string) string {
	suffix := parent
	if base, _, ok := strings.Cut(partition, "_"); ok {
		suffix = strings.TrimPrefix(parent, base+"_")
	}
	name := partition + "_" + suffix
	if len(name) > 63 {
		name = name[:63]
	}
	return name
}

// VideoSearchBackfill is the maintenance job that builds the search documents of videos
// that existed before search (migration 00007); triggers cover every later change.
const VideoSearchBackfill = "video_search_backfill"

// BackfillVideoSearch indexes the next batch of videos (in id order) that have no search
// document yet and moves the job's cursor past them. done is true once the whole
// catalog has been covered; calling it again then does nothing. Safe to run from several
// workers (the job row is locked for the duration of a batch).
func (s *Store) BackfillVideoSearch(ctx context.Context, batch int) (indexed int, done bool, err error) {
	err = s.Tx(ctx, func(tx pgx.Tx) error {
		var cursor string
		var doneAt *time.Time
		err := tx.QueryRow(ctx, `SELECT cursor, done_at FROM maintenance_jobs WHERE job = $1 FOR UPDATE`, VideoSearchBackfill).
			Scan(&cursor, &doneAt)
		if errors.Is(err, pgx.ErrNoRows) || (err == nil && doneAt != nil) {
			done = true
			return nil
		}
		if err != nil {
			return err
		}
		var last string
		var seen int
		err = tx.QueryRow(ctx, `
			WITH b AS (SELECT id FROM videos WHERE id > $1 ORDER BY id LIMIT $2),
			todo AS (SELECT id FROM b WHERE NOT EXISTS (SELECT 1 FROM video_search s WHERE s.video_id = b.id)),
			refreshed AS (SELECT count(*) AS n FROM todo CROSS JOIN LATERAL video_search_refresh_meta(todo.id) f)
			SELECT COALESCE((SELECT max(id) FROM b), ''), (SELECT count(*) FROM b)::int, (SELECT n FROM refreshed)::int`,
			cursor, batch).Scan(&last, &seen, &indexed)
		if err != nil {
			return err
		}
		done = seen < batch
		if last == "" {
			last = cursor
		}
		_, err = tx.Exec(ctx, `
			UPDATE maintenance_jobs SET cursor = $2, done_at = CASE WHEN $3 THEN now() END, updated_at = now()
			WHERE job = $1`, VideoSearchBackfill, last, done)
		return err
	})
	return indexed, done, err
}
