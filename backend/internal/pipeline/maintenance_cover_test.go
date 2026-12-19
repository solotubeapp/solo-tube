package pipeline

import (
	"context"
	"errors"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/testutil"
)

var errDB = errors.New("db down")

// hookDB fails the statements whose SQL contains fail, and runs on once a transaction
// that ran a statement containing match has committed.
type hookDB struct {
	store.DB
	match, fail string
	on          func()
}

func (d hookDB) check(sql string) bool {
	return d.fail != "" && strings.Contains(sql, d.fail)
}

func (d hookDB) Query(ctx context.Context, sql string, args ...any) (pgx.Rows, error) {
	if d.check(sql) {
		return nil, errDB
	}
	return d.DB.Query(ctx, sql, args...)
}

func (d hookDB) QueryRow(ctx context.Context, sql string, args ...any) pgx.Row {
	if d.check(sql) {
		return errRow{}
	}
	return d.DB.QueryRow(ctx, sql, args...)
}

func (d hookDB) Begin(ctx context.Context) (pgx.Tx, error) {
	tx, err := d.DB.Begin(ctx)
	return &hookTx{Tx: tx, d: d}, err
}

type hookTx struct {
	pgx.Tx
	d     hookDB
	armed bool
}

func (t *hookTx) QueryRow(ctx context.Context, sql string, args ...any) pgx.Row {
	if t.d.match != "" && strings.Contains(sql, t.d.match) {
		t.armed = true
	}
	return t.Tx.QueryRow(ctx, sql, args...)
}

func (t *hookTx) Commit(ctx context.Context) error {
	err := t.Tx.Commit(ctx)
	if t.armed {
		t.d.on()
	}
	return err
}

type errRow struct{}

func (errRow) Scan(...any) error { return errDB }

func TestMaintenanceStops(t *testing.T) {
	r := newRig(t)
	testutil.SeedCatalog(t, r.env.Store)
	r.env.Exec(`INSERT INTO videos (id, channel_id, title, published_at, duration_sec, status)
	      SELECT 'bulk' || lpad(g::text, 7, '0'), $1, 't', now(), 100, 'discovered' FROM generate_series(1, 450) g`, testutil.ChannelID)
	// The partition index step fails.
	r.p.Store = r.env.Store.WithDB(hookDB{DB: r.env.Pool, fail: "pg_get_indexdef"})
	if err := r.p.RunMaintenance(context.Background(), 0); !errors.Is(err, errDB) {
		t.Fatal(err)
	}
	// A run cancelled after a batch of either backfill stops there.
	for _, job := range []string{store.VideoLemmasBackfill, store.VideoSearchBackfill} {
		r.env.Exec(`UPDATE maintenance_jobs SET cursor = '', done_at = NULL WHERE job = $1`, job)
		ctx, cancel := context.WithCancel(context.Background())
		marker := "video_lemmas_refresh"
		if job == store.VideoSearchBackfill {
			marker = "video_search_refresh_meta"
		}
		r.p.Store = r.env.Store.WithDB(hookDB{DB: r.env.Pool, match: marker, on: cancel})
		if err := r.p.RunMaintenance(ctx, 0); !errors.Is(err, context.Canceled) {
			t.Fatalf("%s: %v", job, err)
		}
		cancel()
		r.env.Exec(`UPDATE maintenance_jobs SET done_at = now() WHERE job = $1`, job)
	}
	// Clips: the video read after the track fails.
	r.p.Store = r.env.Store.WithDB(hookDB{DB: r.env.Pool, fail: "FROM videos v JOIN channels"})
	if err := r.p.ProcessClips(context.Background(), testutil.VideoIDs[0]); !errors.Is(err, errDB) {
		t.Fatal(err)
	}
}
