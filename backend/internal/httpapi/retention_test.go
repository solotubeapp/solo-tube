package httpapi

import (
	"context"
	"log/slog"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/config"
	"github.com/solotubeapp/solo-tube/backend/internal/pipeline"
	"github.com/solotubeapp/solo-tube/backend/internal/ratelimit"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

type feedPage struct {
	Items []struct {
		ID string `json:"id"`
	} `json:"items"`
	RequestID string `json:"request_id"`
}

// For You is ranked once and reused for a few minutes; a follow (or feedback, a finished
// video, a profile change) drops it. Only a sample of lists goes to rec_requests, with
// at most recLogItems items (final review #10).
func TestForYouCacheAndRecLogSampling(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	e.api.Feed.CacheTTL = 5 * time.Minute
	const tok = "dev:feeder"
	uid := e.userID(tok)
	recRows := func() int {
		var n int
		must(t, e.st.Pool.QueryRow(ctx, `SELECT count(*) FROM rec_requests WHERE user_id = $1`, uid).Scan(&n))
		return n
	}

	var p1, p2, p3 feedPage
	if code := e.do("GET", "/v1/feed/for_you", tok, nil, &p1); code != 200 || len(p1.Items) != 3 {
		t.Fatalf("first: %d %+v", code, p1)
	}
	if code := e.do("GET", "/v1/feed/for_you", tok, nil, &p2); code != 200 || p2.RequestID != p1.RequestID || len(p2.Items) != 3 {
		t.Fatalf("Home opened again within the TTL was ranked again: %s vs %s", p2.RequestID, p1.RequestID)
	}
	if recRows() != 0 {
		t.Fatal("logged with RecLogSample = 0")
	}
	if code := e.do("PUT", "/v1/channels/UCtest00000000000000000a/follow", tok, nil, nil); code != 204 {
		t.Fatalf("follow: %d", code)
	}
	if code := e.do("GET", "/v1/feed/for_you", tok, nil, &p3); code != 200 || p3.RequestID == p1.RequestID {
		t.Fatalf("follow did not drop the cached list: %d %s", code, p3.RequestID)
	}

	// Every list sampled: one row per ranking (not per cached open).
	e.api.Feed.RecLogSample = 1
	e.api.Feed.Invalidate(ctx, uid)
	e.do("GET", "/v1/feed/for_you", tok, nil, &p1)
	e.do("GET", "/v1/feed/for_you", tok, nil, &p2)
	if n := recRows(); n != 1 {
		t.Fatalf("rec_requests rows = %d, want 1", n)
	}
	// Progress that finishes a video drops the cache too.
	if code := e.do("PUT", "/v1/videos/vid00000001/progress", tok, map[string]any{"position_sec": 295, "duration_sec": 300, "completed": true}, nil); code != 204 {
		t.Fatalf("progress: %d", code)
	}
	e.do("GET", "/v1/feed/for_you", tok, nil, &p3)
	if p3.RequestID == p2.RequestID || recRows() != 2 {
		t.Fatalf("finished video did not drop the cache: rows %d", recRows())
	}
	for _, it := range p3.Items {
		if it.ID == "vid00000001" {
			t.Fatal("finished video still in For You")
		}
	}
	// Account deletion detaches the rows (partitioned table, migration 00014).
	if code := e.do("DELETE", "/v1/me", tok, nil, nil); code != 204 {
		t.Fatal("delete")
	}
	if n := recRows(); n != 0 {
		t.Fatalf("rec_requests still tied to a deleted user: %d", n)
	}
}

// The maintenance job keeps partitions ready ahead and drops months past the retention
// of events and rec_requests (final review #10, #33).
func TestRetentionDropsOldPartitions(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	exec := func(q string, args ...any) {
		t.Helper()
		_, err := e.st.Pool.Exec(ctx, q, args...)
		must(t, err)
	}
	exec(`CREATE TABLE events_2024_01 PARTITION OF events FOR VALUES FROM ('2024-01-01') TO ('2024-02-01')`)
	exec(`INSERT INTO events (event_id, event_type, server_ts) VALUES (gen_random_uuid(), 'view', '2024-01-15')`)
	exec(`INSERT INTO events (event_id, event_type) VALUES (gen_random_uuid(), 'view')`)
	exec(`INSERT INTO rec_requests (request_id, surface, model_version, items) VALUES (gen_random_uuid(), 'for_you', 'v', '[]')`)

	partitions := func(parent string) map[string]bool {
		rows, err := e.st.Pool.Query(ctx, `SELECT c.relname FROM pg_inherits i JOIN pg_class c ON c.oid = i.inhrelid WHERE i.inhparent = $1::regclass`, parent)
		must(t, err)
		out := map[string]bool{}
		for rows.Next() {
			var n string
			must(t, rows.Scan(&n))
			out[n] = true
		}
		return out
	}
	now := time.Now().UTC()
	ahead := func(months int) string {
		return now.AddDate(0, months, 1-now.Day()).Format("2006_01")
	}

	p := &pipeline.Pipeline{Store: e.st, Log: slog.New(slog.NewTextHandler(tlog{t}, nil)),
		Cfg: config.Config{EventsRetentionDays: 400, RecRequestsRetentionDays: 90}}
	must(t, p.RunMaintenance(ctx, time.Minute))
	ev := partitions("events")
	if ev["events_2024_01"] {
		t.Fatal("events partition past the retention kept")
	}
	for m := 0; m <= pipeline.PartitionsAhead; m++ {
		if !ev["events_"+ahead(m)] {
			t.Fatalf("events_%s not created ahead: %v", ahead(m), ev)
		}
	}
	var n int
	must(t, e.st.Pool.QueryRow(ctx, `SELECT count(*) FROM events`).Scan(&n))
	if n != 1 {
		t.Fatalf("current events lost: %d", n)
	}
	rr := partitions("rec_requests")
	if !rr["rec_requests_legacy"] || !rr["rec_requests_"+ahead(pipeline.PartitionsAhead)] {
		t.Fatalf("rec_requests partitions: %v", rr)
	}

	// Months later: the old rows (rec_requests_legacy ends with the migration's month) go.
	dropped, err := e.st.DropPartitionsBefore(ctx, store.RecRequestsTable, now.AddDate(0, 2, 0))
	must(t, err)
	if len(dropped) == 0 || dropped[0] != "rec_requests_legacy" {
		t.Fatalf("dropped %v", dropped)
	}
	must(t, e.st.Pool.QueryRow(ctx, `SELECT count(*) FROM rec_requests`).Scan(&n))
	if n != 0 {
		t.Fatalf("rows left: %d", n)
	}
	// Writes still land (in a partition the job created ahead).
	must(t, e.st.EnsureMonthlyPartitions(ctx, store.RecRequestsTable, 2))
	exec(`INSERT INTO rec_requests (request_id, surface, model_version, items, created_at) VALUES (gen_random_uuid(), 'for_you', 'v', '[]', now() + interval '40 days')`)
	if _, err := e.st.DropPartitionsBefore(ctx, "users", now); err == nil {
		t.Fatal("dropping partitions of an arbitrary table allowed")
	}
}

// The API's fixed-window limiter sets the counter and its expiry in one step (#31).
func TestRateLimitKeysAlwaysExpire(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	for range 3 {
		e.do("GET", "/v1/me", "dev:limited", nil, nil)
	}
	keys, err := e.rdb.Keys(ctx, "rl:api:*").Result()
	must(t, err)
	if len(keys) == 0 {
		t.Fatal("no limiter key")
	}
	for _, k := range keys {
		if ttl := e.rdb.PTTL(ctx, k).Val(); ttl <= 0 || ttl > time.Minute+time.Second {
			t.Fatalf("%s ttl %v", k, ttl)
		}
	}
	// A counter left without expiry by the old two-step code heals on its next use.
	must(t, e.rdb.Set(ctx, keys[0], 5, 0).Err())
	n, err := ratelimit.Incr(ctx, e.rdb, keys[0], time.Minute)
	if err != nil || n != 6 || e.rdb.PTTL(ctx, keys[0]).Val() <= 0 {
		t.Fatalf("heal: %d %v", n, err)
	}
}
