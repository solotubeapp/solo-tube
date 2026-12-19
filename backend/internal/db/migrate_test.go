package db

import (
	"context"
	"errors"
	neturl "net/url"
	"os"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/jackc/pgx/v5/stdlib"
	"github.com/pressly/goose/v3"

	"github.com/solotubeapp/solo-tube/backend/migrations"
)

// Migrations apply in order on an empty database, the wave-2 ones roll back cleanly
// (their Down sections) and apply again: the non-transactional 00007 must be re-runnable.
//
//	TEST_DATABASE_URL=postgres://solotube:solotube@localhost:5432/solotube_test?sslmode=disable go test ./internal/db/
//
// It works on its own scratch database (<name>_migrations), so it can run in parallel
// with the packages whose tests reset the schema of TEST_DATABASE_URL.
func TestMigrationsUpDownUp(t *testing.T) {
	base := os.Getenv("TEST_DATABASE_URL")
	if base == "" {
		t.Skip("TEST_DATABASE_URL not set")
	}
	ctx := context.Background()
	url := scratchDatabase(t, base)
	exec := func(sql string, args ...any) {
		t.Helper()
		c, err := pgx.Connect(ctx, url)
		if err != nil {
			t.Fatal(err)
		}
		defer c.Close(ctx)
		if _, err := c.Exec(ctx, sql, args...); err != nil {
			t.Fatal(err)
		}
	}
	if err := Migrate(ctx, url); err != nil {
		t.Fatal(err)
	}
	// A wave-1 catalog: these rows exist before the wave-2 migrations in production.
	exec(`INSERT INTO channels (id, title) VALUES ('UCmig0000000000000000000', 'Migration Channel')`)
	exec(`INSERT INTO videos (id, channel_id, title, published_at, duration_sec, status)
	      VALUES ('migvideo001', 'UCmig0000000000000000000', 'Cooking pasta at home', now(), 300, 'ready')`)

	pool, err := pgxpool.New(ctx, url)
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	sqldb := stdlib.OpenDBFromPool(pool)
	defer sqldb.Close()
	goose.SetBaseFS(migrations.FS)
	goose.SetLogger(goose.NopLogger())
	if err := goose.SetDialect("postgres"); err != nil {
		t.Fatal(err)
	}
	if err := goose.DownToContext(ctx, sqldb, ".", 5); err != nil {
		t.Fatalf("down to 5: %v", err)
	}
	var n int
	if err := pool.QueryRow(ctx, `SELECT count(*) FROM pg_class WHERE relname IN
		('video_search', 'clips', 'notifications', 'push_schedule', 'maintenance_jobs', 'follows_channel_user_idx')`).Scan(&n); err != nil {
		t.Fatal(err)
	}
	if n != 0 {
		t.Fatalf("%d wave-2 relations left after Down", n)
	}
	if err := pool.QueryRow(ctx, `SELECT count(*) FROM pg_indexes WHERE indexname = 'follows_channel_idx'`).Scan(&n); err != nil || n != 1 {
		t.Fatalf("follows_channel_idx not restored: %d %v", n, err)
	}

	// Up again, now with a catalog: the existing channel is searchable at once, the
	// existing video is left to the backfill job (no full-table work in the migration).
	if err := goose.UpContext(ctx, sqldb, "."); err != nil {
		t.Fatalf("up again: %v", err)
	}
	var doc string
	if err := pool.QueryRow(ctx, `SELECT search_doc::text FROM channels WHERE id = 'UCmig0000000000000000000'`).Scan(&doc); err != nil || doc == "" {
		t.Fatalf("channel search_doc = %q %v", doc, err)
	}
	var pendingJob bool
	if err := pool.QueryRow(ctx, `SELECT done_at IS NULL FROM maintenance_jobs WHERE job = 'video_search_backfill'`).Scan(&pendingJob); err != nil || !pendingJob {
		t.Fatalf("backfill job must be pending on a non-empty catalog: %v %v", pendingJob, err)
	}
	var invalid int
	if err := pool.QueryRow(ctx, `SELECT count(*) FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
		WHERE NOT i.indisvalid AND c.relkind = 'i'`).Scan(&invalid); err != nil || invalid != 0 {
		t.Fatalf("invalid indexes after concurrent builds: %d %v", invalid, err)
	}
	// Running the non-transactional migration's statements twice is harmless (re-run after a failure).
	if err := goose.DownToContext(ctx, sqldb, ".", 6); err != nil {
		t.Fatal(err)
	}
	// As if a first run had stopped half-way: one index built, another left INVALID by a
	// failed concurrent build (simulated through the catalog; the test role is a superuser).
	exec(`CREATE INDEX follows_channel_user_idx ON follows (channel_id, user_id)`)
	exec(`CREATE UNIQUE INDEX user_devices_push_token_key ON user_devices (user_id)`)
	exec(`UPDATE pg_index SET indisvalid = false WHERE indexrelid = 'user_devices_push_token_key'::regclass`)
	if err := goose.UpContext(ctx, sqldb, "."); err != nil {
		t.Fatalf("re-run: %v", err)
	}
	var def string
	if err := pool.QueryRow(ctx, `SELECT i.indisvalid::text || ' ' || pg_get_indexdef(i.indexrelid) FROM pg_index i
		WHERE i.indexrelid = 'user_devices_push_token_key'::regclass`).Scan(&def); err != nil ||
		def != "true CREATE UNIQUE INDEX user_devices_push_token_key ON public.user_devices USING btree (push_token) WHERE (push_token IS NOT NULL)" {
		t.Fatalf("invalid index not rebuilt: %q %v", def, err)
	}
}

// scratchDatabase creates an empty database next to the test database and returns its URL.
func scratchDatabase(t *testing.T, base string) string {
	t.Helper()
	ctx := context.Background()
	u, err := neturl.Parse(base)
	if err != nil {
		t.Fatal(err)
	}
	name := strings.TrimPrefix(u.Path, "/") + "_migrations"
	admin, err := pgx.Connect(ctx, base)
	if err != nil {
		t.Fatal(err)
	}
	defer admin.Close(ctx)
	ident := pgx.Identifier{name}.Sanitize()
	for _, q := range []string{`DROP DATABASE IF EXISTS ` + ident + ` WITH (FORCE)`, `CREATE DATABASE ` + ident} {
		if _, err := admin.Exec(ctx, q); err != nil {
			t.Fatalf("%s: %v", q, err)
		}
	}
	t.Cleanup(func() {
		c, err := pgx.Connect(context.Background(), base)
		if err == nil {
			_, _ = c.Exec(context.Background(), `DROP DATABASE IF EXISTS `+ident+` WITH (FORCE)`)
			c.Close(context.Background())
		}
	})
	u.Path = "/" + name
	return u.String()
}

// The wave-3 migrations (00009-00013) are safe on a live database and re-runnable:
// users' CHECK is added NOT VALID and validated separately, indexes on existing tables
// are built CONCURRENTLY (an INVALID one left by a failed build is rebuilt), the
// duplicate handle index is gone, and Down/Up/Up round-trips.
func TestWave3MigrationsUpDownUp(t *testing.T) {
	base := os.Getenv("TEST_DATABASE_URL")
	if base == "" {
		t.Skip("TEST_DATABASE_URL not set")
	}
	ctx := context.Background()
	url := scratchDatabase(t, base)
	if err := Migrate(ctx, url); err != nil {
		t.Fatal(err)
	}
	pool, err := pgxpool.New(ctx, url)
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	sqldb := stdlib.OpenDBFromPool(pool)
	defer sqldb.Close()
	goose.SetBaseFS(migrations.FS)
	goose.SetLogger(goose.NopLogger())
	if err := goose.SetDialect("postgres"); err != nil {
		t.Fatal(err)
	}
	count := func(q string, args ...any) int {
		t.Helper()
		var n int
		if err := pool.QueryRow(ctx, q, args...).Scan(&n); err != nil {
			t.Fatalf("%s: %v", q, err)
		}
		return n
	}
	check := func(when string) {
		t.Helper()
		if n := count(`SELECT count(*) FROM pg_constraint WHERE conname = 'users_bonus_translations_check' AND convalidated`); n != 1 {
			t.Fatalf("%s: users bonus CHECK validated: %d", when, n)
		}
		if n := count(`SELECT count(*) FROM pg_indexes WHERE indexname = 'channels_handle_lower_idx'`); n != 0 {
			t.Fatalf("%s: duplicate handle index still built", when)
		}
		if n := count(`SELECT count(*) FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
			WHERE NOT i.indisvalid AND c.relkind = 'i'`); n != 0 {
			t.Fatalf("%s: %d invalid indexes", when, n)
		}
		for _, ix := range []string{"user_devices_premium_idx", "user_devices_premium_seen_idx", "video_tags_tag_idx", "referral_redemptions_pending_idx"} {
			if n := count(`SELECT count(*) FROM pg_indexes WHERE indexname = $1`, ix); n != 1 {
				t.Fatalf("%s: index %s missing", when, ix)
			}
		}
		for _, col := range []string{"premium_removed_at", "premium_removed_reason", "key_hash"} {
			if n := count(`SELECT count(*) FROM information_schema.columns WHERE table_name = 'user_devices' AND column_name = $1`, col); n != 1 {
				t.Fatalf("%s: user_devices.%s missing", when, col)
			}
		}
	}
	check("first up")
	if err := goose.DownToContext(ctx, sqldb, ".", 8); err != nil {
		t.Fatalf("down to 8: %v", err)
	}
	if n := count(`SELECT count(*) FROM pg_class WHERE relname IN ('subscriptions', 'device_removals', 'referral_codes', 'short_links',
		'seasonal_config', 'channel_suggestions', 'user_devices_premium_idx', 'video_tags_tag_idx')`); n != 0 {
		t.Fatalf("%d wave-3 relations left after Down", n)
	}
	if n := count(`SELECT count(*) FROM information_schema.columns WHERE table_name IN ('users', 'user_devices')
		AND column_name IN ('bonus_translations', 'premium_at', 'premium_removed_at', 'key_hash')`); n != 0 {
		t.Fatalf("%d wave-3 columns left after Down", n)
	}
	if err := goose.UpContext(ctx, sqldb, "."); err != nil {
		t.Fatalf("up again: %v", err)
	}
	check("second up")

	// A first run that stopped half-way: 00009's slot index left INVALID by a failed
	// concurrent build. Running again rebuilds it.
	if err := goose.DownToContext(ctx, sqldb, ".", 8); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `ALTER TABLE user_devices ADD COLUMN premium_at timestamptz`); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `CREATE INDEX user_devices_premium_idx ON user_devices (device_id)`); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `UPDATE pg_index SET indisvalid = false WHERE indexrelid = 'user_devices_premium_idx'::regclass`); err != nil {
		t.Fatal(err)
	}
	if err := goose.UpContext(ctx, sqldb, "."); err != nil {
		t.Fatalf("re-run: %v", err)
	}
	check("re-run")
	var def string
	if err := pool.QueryRow(ctx, `SELECT pg_get_indexdef('user_devices_premium_idx'::regclass)`).Scan(&def); err != nil ||
		def != "CREATE INDEX user_devices_premium_idx ON public.user_devices USING btree (user_id) WHERE (premium_at IS NOT NULL)" {
		t.Fatalf("invalid index not rebuilt: %q %v", def, err)
	}
}

// 00016 retires topic 7 (TV Shows): channels and suggestions move to fun (10), videos
// tagged only tv move to their channel's topic (or fun), mixed videos drop tv and are
// renormalised, learners lose it; a trigger keeps new rows off retired topics; Down
// un-retires it and drops the guard; Up runs again.
func TestRetireTVTopicMigration(t *testing.T) {
	base := os.Getenv("TEST_DATABASE_URL")
	if base == "" {
		t.Skip("TEST_DATABASE_URL not set")
	}
	ctx := context.Background()
	url := scratchDatabase(t, base)
	pool, err := pgxpool.New(ctx, url)
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	sqldb := stdlib.OpenDBFromPool(pool)
	defer sqldb.Close()
	goose.SetBaseFS(migrations.FS)
	goose.SetLogger(goose.NopLogger())
	if err := goose.SetDialect("postgres"); err != nil {
		t.Fatal(err)
	}
	if err := goose.UpToContext(ctx, sqldb, ".", 15); err != nil {
		t.Fatalf("up to 15: %v", err)
	}
	exec := func(sql string, args ...any) error {
		_, err := pool.Exec(ctx, sql, args...)
		return err
	}
	mustExec := func(sql string, args ...any) {
		t.Helper()
		if err := exec(sql, args...); err != nil {
			t.Fatalf("%s: %v", sql, err)
		}
	}
	// Channels: default tv, default science, no default.
	mustExec(`INSERT INTO channels (id, title, default_topic_id) VALUES
		('UCtv', 'TV', 7), ('UCsci', 'Science', 3), ('UCnone', 'None', NULL)`)
	mustExec(`INSERT INTO videos (id, channel_id, title, published_at, duration_sec, status) VALUES
		('only_tv_tv', 'UCtv', 'a', now(), 300, 'ready'),
		('only_tv_sc', 'UCsci', 'b', now(), 300, 'ready'),
		('only_tv_no', 'UCnone', 'c', now(), 300, 'ready'),
		('mixed', 'UCsci', 'd', now(), 300, 'ready'),
		('mixed_two', 'UCnone', 'e', now(), 300, 'ready'),
		('no_tv', 'UCtv', 'f', now(), 300, 'ready')`)
	mustExec(`INSERT INTO video_topics (video_id, topic_id, weight) VALUES
		('only_tv_tv', 7, 1), ('only_tv_sc', 7, 1), ('only_tv_no', 7, 1),
		('mixed', 7, 0.5), ('mixed', 2, 0.3), ('mixed', 3, 0.2),
		('mixed_two', 7, 0.6), ('mixed_two', 10, 0.4),
		('no_tv', 1, 0.7), ('no_tv', 9, 0.3)`)
	mustExec(`INSERT INTO users (id, firebase_uid) VALUES
		('00000000-0000-0000-0000-000000000001', 'u1'), ('00000000-0000-0000-0000-000000000002', 'u2')`)
	mustExec(`INSERT INTO user_topics (user_id, topic_id) VALUES
		('00000000-0000-0000-0000-000000000001', 7), ('00000000-0000-0000-0000-000000000001', 2),
		('00000000-0000-0000-0000-000000000001', 3), ('00000000-0000-0000-0000-000000000002', 1)`)
	mustExec(`INSERT INTO channel_suggestions (ref, input, topic_id) VALUES ('@tvsug', '@tvsug', 7), ('@biz', '@biz', 1)`)

	if err := goose.UpToContext(ctx, sqldb, ".", 16); err != nil {
		t.Fatalf("up to 16: %v", err)
	}
	topicsOf := func(vid string) map[int16]float64 {
		t.Helper()
		rows, err := pool.Query(ctx, `SELECT topic_id, weight FROM video_topics WHERE video_id = $1`, vid)
		if err != nil {
			t.Fatal(err)
		}
		defer rows.Close()
		m := map[int16]float64{}
		for rows.Next() {
			var id int16
			var w float32
			if err := rows.Scan(&id, &w); err != nil {
				t.Fatal(err)
			}
			m[id] = float64(w)
		}
		return m
	}
	near := func(a, b float64) bool { return a-b < 1e-6 && b-a < 1e-6 }
	want := map[string]map[int16]float64{
		"only_tv_tv": {10: 1}, // channel default was tv, now fun
		"only_tv_sc": {3: 1},  // channel default
		"only_tv_no": {10: 1}, // no channel default
		"mixed":      {2: 0.6, 3: 0.4},
		"mixed_two":  {10: 1},
		"no_tv":      {1: 0.7, 9: 0.3},
	}
	for vid, w := range want {
		got := topicsOf(vid)
		if len(got) != len(w) {
			t.Fatalf("%s topics = %v, want %v", vid, got, w)
		}
		for id, x := range w {
			if !near(got[id], x) {
				t.Fatalf("%s topics = %v, want %v", vid, got, w)
			}
		}
	}
	count := func(q string, args ...any) int {
		t.Helper()
		var n int
		if err := pool.QueryRow(ctx, q, args...).Scan(&n); err != nil {
			t.Fatalf("%s: %v", q, err)
		}
		return n
	}
	for q, n := range map[string]int{
		`SELECT count(*) FROM topics WHERE id = 7 AND slug = 'tv' AND retired_at IS NOT NULL`:                      1,
		`SELECT count(*) FROM topics WHERE retired_at IS NULL`:                                                     9,
		`SELECT count(*) FROM video_topics WHERE topic_id = 7`:                                                     0,
		`SELECT count(*) FROM user_topics WHERE topic_id = 7`:                                                      0,
		`SELECT count(*) FROM user_topics WHERE user_id = '00000000-0000-0000-0000-000000000001'`:                  2,
		`SELECT count(*) FROM user_topics WHERE user_id = '00000000-0000-0000-0000-000000000002'`:                  1,
		`SELECT count(*) FROM channels WHERE id = 'UCtv' AND default_topic_id = 10`:                                1,
		`SELECT count(*) FROM channels WHERE id = 'UCsci' AND default_topic_id = 3`:                                1,
		`SELECT count(*) FROM channels WHERE id = 'UCnone' AND default_topic_id IS NULL`:                           1,
		`SELECT count(*) FROM channel_suggestions WHERE (ref, topic_id) IN (('@tvsug', 10), ('@biz', 1))`:          2,
		`SELECT count(*) FROM (SELECT video_id FROM video_topics GROUP BY 1 HAVING abs(sum(weight) - 1) > 1e-5) s`: 0,
	} {
		if got := count(q); got != n {
			t.Fatalf("%s = %d, want %d", q, got, n)
		}
	}

	// The guard: no new row may point at a retired topic.
	guarded := func(when string) {
		t.Helper()
		for _, q := range []string{
			`INSERT INTO video_topics (video_id, topic_id, weight) VALUES ('no_tv', 7, 0.1)`,
			`UPDATE video_topics SET topic_id = 7 WHERE video_id = 'only_tv_sc'`,
			`INSERT INTO user_topics (user_id, topic_id) VALUES ('00000000-0000-0000-0000-000000000002', 7)`,
			`UPDATE user_topics SET topic_id = 7 WHERE user_id = '00000000-0000-0000-0000-000000000002'`,
			`INSERT INTO channels (id, title, default_topic_id) VALUES ('UCnew', 'New', 7)`,
			`UPDATE channels SET default_topic_id = 7 WHERE id = 'UCsci'`,
			`INSERT INTO channel_suggestions (ref, input, topic_id) VALUES ('@new', '@new', 7)`,
			`UPDATE channel_suggestions SET topic_id = 7 WHERE ref = '@biz'`,
		} {
			err := exec(q)
			var pgErr *pgconn.PgError
			if !errors.As(err, &pgErr) || pgErr.Code != "23514" || !strings.Contains(pgErr.Message, "topic 7 is retired") {
				t.Fatalf("%s: %s accepted or wrong error: %v", when, q, err)
			}
		}
		// Active topics and NULLs still go through.
		mustExec(`INSERT INTO channels (id, title, default_topic_id) VALUES ('UCok', 'OK', 8), ('UCnull', 'Null', NULL)`)
		mustExec(`UPDATE channels SET default_topic_id = 9 WHERE id = 'UCok'`)
		mustExec(`INSERT INTO user_topics (user_id, topic_id) VALUES ('00000000-0000-0000-0000-000000000002', 8)`)
		mustExec(`DELETE FROM channels WHERE id IN ('UCok', 'UCnull')`)
		mustExec(`DELETE FROM user_topics WHERE topic_id = 8`)
	}
	guarded("first up")

	// Rows already on a topic that is retired later are left alone when other columns change.
	mustExec(`UPDATE topics SET retired_at = now() WHERE id = 9`)
	mustExec(`UPDATE video_topics SET weight = 0.3 WHERE video_id = 'no_tv' AND topic_id = 9`)
	mustExec(`UPDATE channels SET title = 'Renamed' WHERE id = 'UCsci'`)
	mustExec(`UPDATE topics SET retired_at = NULL WHERE id = 9`)

	if err := goose.DownToContext(ctx, sqldb, ".", 15); err != nil {
		t.Fatalf("down to 15: %v", err)
	}
	if n := count(`SELECT count(*) FROM information_schema.columns WHERE table_name = 'topics' AND column_name = 'retired_at'`); n != 0 {
		t.Fatal("topics.retired_at left after Down")
	}
	if n := count(`SELECT count(*) FROM pg_proc WHERE proname = 'topic_not_retired'`); n != 0 {
		t.Fatal("guard function left after Down")
	}
	if n := count(`SELECT count(*) FROM pg_trigger WHERE tgname LIKE '%topic_active'`); n != 0 {
		t.Fatalf("%d guard triggers left after Down", n)
	}
	mustExec(`INSERT INTO user_topics (user_id, topic_id) VALUES ('00000000-0000-0000-0000-000000000002', 7)`)

	if err := goose.UpContext(ctx, sqldb, "."); err != nil {
		t.Fatalf("up again: %v", err)
	}
	if n := count(`SELECT count(*) FROM user_topics WHERE topic_id = 7`); n != 0 {
		t.Fatal("second up left learners on tv")
	}
	guarded("second up")
}
