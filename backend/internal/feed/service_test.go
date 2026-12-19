package feed

import (
	"context"
	"errors"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/redis/go-redis/v9"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/testutil"
)

var bg = context.Background()

var errDB = errors.New("db down")

// failFrom fails every statement from the from-th on (1-based; 0 = none).
type failFrom struct {
	store.DB
	n    *atomic.Int32
	from int32
}

func (d failFrom) fail() bool { return d.from > 0 && d.n.Add(1) >= d.from }

func (d failFrom) Query(ctx context.Context, sql string, args ...any) (pgx.Rows, error) {
	if d.fail() {
		return nil, errDB
	}
	return d.DB.Query(ctx, sql, args...)
}

func (d failFrom) Exec(ctx context.Context, sql string, args ...any) (pgconn.CommandTag, error) {
	if d.fail() {
		return pgconn.CommandTag{}, errDB
	}
	return d.DB.Exec(ctx, sql, args...)
}

func failing(env *testutil.Env, from int32) *store.Store {
	return env.Store.WithDB(failFrom{DB: env.Pool, n: new(atomic.Int32), from: from})
}

// big seeds 400 ready, embedded videos at level 5 (with a clip each) on top of the
// seeded catalog, and a learner whose interest vector matches them.
func big(t *testing.T) (*testutil.Env, uuid.UUID) {
	env := testutil.DB(t)
	testutil.SeedCatalog(t, env.Store)
	env.Exec(`INSERT INTO videos (id, channel_id, title, published_at, duration_sec, status, level, embedding, ready_at)
		SELECT 'bulk' || lpad(i::text, 7, '0'), $1, 'Bulk ' || i, now() - i * interval '1 minute', 300, 'ready', 5,
		       (SELECT embedding FROM videos WHERE id = $2), now() - i * interval '1 minute'
		FROM generate_series(1, 400) i`, testutil.ChannelID, testutil.VideoIDs[0])
	env.Exec(`INSERT INTO clips (id, video_id, start_sec, end_sec, first_cue, last_cue, title, level)
		SELECT gen_random_uuid(), 'bulk' || lpad(i::text, 7, '0'), 0, 20, 1, 2, 'Clip ' || i, 5 FROM generate_series(1, 400) i`)
	// Fresh clips (newest) and popular ones (oldest) are different sets: over 300 in all.
	env.Exec(`UPDATE clips SET created_at = now() - substr(video_id, 5)::int * interval '1 minute', popularity = substr(video_id, 5)::int / 400.0`)
	env.Exec(`INSERT INTO trending_scores (video_id, score) SELECT 'bulk' || lpad(i::text, 7, '0'), i FROM generate_series(1, 100) i`)
	u := uuid.New()
	env.Exec(`INSERT INTO users (id, firebase_uid, interest) VALUES ($1, $2, (SELECT embedding FROM videos WHERE id = $3))`, u, "fb-"+u.String(), testutil.VideoIDs[0])
	return env, u
}

func hooked(env *testutil.Env, h redis.Hook) *redis.Client {
	opt, _ := redis.ParseURL(env.RedisURL)
	c := redis.NewClient(opt)
	c.AddHook(h)
	return c
}

func TestListsAndPaging(t *testing.T) {
	env, u := big(t)
	s := &Service{Store: env.Store, Redis: env.Redis, RecLogSample: 1, CacheTTL: time.Minute}
	p, err := s.ForYou(bg, u, 5, "", 20)
	if err != nil || len(p.Items) != 20 || p.NextCursor == "" {
		t.Fatalf("for you: %d %q %v", len(p.Items), p.NextCursor, err)
	}
	var n int
	testutil.Must(t, env.Pool.QueryRow(bg, `SELECT jsonb_array_length(items) FROM rec_requests WHERE surface = 'for_you'`).Scan(&n))
	if n == 0 {
		t.Fatal("ranked list not logged")
	}
	raw, err := env.Redis.Get(bg, listKey(u, "for_you", uuid.MustParse(p.RequestID))).Result()
	testutil.Must(t, err)
	if strings.Count(raw, ",")+1 != listLimit {
		t.Fatalf("cached list of %d, want it cut to %d", strings.Count(raw, ",")+1, listLimit)
	}
	// The end of the list, and past it.
	if p, err := s.ForYou(bg, u, 5, p.RequestID+":290", 20); err != nil || len(p.Items) != 10 || p.NextCursor != "" {
		t.Fatalf("last page: %d %q %v", len(p.Items), p.NextCursor, err)
	}
	if p, err := s.ForYou(bg, u, 5, p.RequestID+":300", 20); err != nil || len(p.Items) != 0 {
		t.Fatalf("past the end: %d %v", len(p.Items), err)
	}

	c, err := s.ClipsForYou(bg, u, 5, "", 20)
	if err != nil || len(c.Items) != 20 || c.NextCursor == "" {
		t.Fatalf("clips: %d %v", len(c.Items), err)
	}
	if c2, err := s.ClipsForYou(bg, u, 5, c.RequestID+":300", 20); err != nil || len(c2.Items) != 0 {
		t.Fatalf("clips past the end: %v %v", c2, err)
	}
	if c2, err := s.ClipsForYou(bg, u, 5, c.NextCursor, 20); err != nil || len(c2.Items) != 20 {
		t.Fatalf("clips page 2: %d %v", len(c2.Items), err)
	}

	tr, err := s.Trending(bg, u, 5, "", 20)
	if err != nil || len(tr.Items) != 20 || tr.Items[0].ID != "bulk0000100" {
		t.Fatalf("trending: %v", err)
	}
	if tr2, err := s.Trending(bg, u, 5, tr.NextCursor, 20); err != nil || len(tr2.Items) != 20 {
		t.Fatalf("trending page 2: %v", err)
	}

	testutil.Must(t, env.Store.Follow(bg, u, testutil.ChannelID))
	f, err := s.Following(bg, u, "", 5)
	if err != nil || len(f.Items) != 5 || f.NextCursor == "" {
		t.Fatalf("following: %v", err)
	}
	f2, err := s.Following(bg, u, f.NextCursor, 5)
	if err != nil || len(f2.Items) != 5 || f2.Items[0].ID == f.Items[4].ID {
		t.Fatalf("following page 2: %v %v", f2.Items, err)
	}
	// Saved clips page by save time.
	rows, err := env.Pool.Query(bg, `SELECT id FROM clips ORDER BY id LIMIT 6`)
	testutil.Must(t, err)
	clipIDs, err := pgx.CollectRows(rows, pgx.RowTo[uuid.UUID])
	testutil.Must(t, err)
	for _, id := range clipIDs {
		testutil.Must(t, env.Store.SaveClip(bg, u, id))
	}
	sv, err := s.SavedClips(bg, u, "", 5)
	if err != nil || len(sv.Items) != 5 || sv.NextCursor == "" {
		t.Fatalf("saved: %v", err)
	}
	if sv2, err := s.SavedClips(bg, u, sv.NextCursor, 5); err != nil || len(sv2.Items) != 1 {
		t.Fatalf("saved page 2: %v", err)
	}
	if _, err := s.SavedClips(bg, u, "bad", 5); !errors.Is(err, ErrBadCursor) {
		t.Fatal(err)
	}
	if _, err := s.ForYou(bg, u, 5, "bad", 5); !errors.Is(err, ErrBadCursor) {
		t.Fatal(err)
	}
	for _, bad := range []string{"x_y", "123"} {
		if _, err := s.Following(bg, u, bad, 5); !errors.Is(err, ErrBadCursor) {
			t.Fatalf("%q: %v", bad, err)
		}
	}
	for name, get := range map[string]func(string) (ClipPage, error){
		"following": func(cur string) (ClipPage, error) { return s.ClipsFollowing(bg, u, cur, 5) },
		"channel":   func(cur string) (ClipPage, error) { return s.ClipsOfChannel(bg, u, testutil.ChannelID, cur, 5) },
	} {
		p1, err := get("")
		if err != nil || len(p1.Items) != 5 || p1.NextCursor == "" {
			t.Fatalf("%s: %v", name, err)
		}
		p2, err := get(p1.NextCursor)
		if err != nil || len(p2.Items) != 5 || p2.Items[0].ID == p1.Items[4].ID {
			t.Fatalf("%s page 2: %v", name, err)
		}
		if _, err := get("bad"); !errors.Is(err, ErrBadCursor) {
			t.Fatalf("%s bad cursor: %v", name, err)
		}
	}
}

func TestCachedFirstPage(t *testing.T) {
	env, u := big(t)
	s := &Service{Store: env.Store, Redis: env.Redis, CacheTTL: time.Minute}
	var none *Service
	none.Invalidate(bg, u) // no service, no cache: nothing to do
	env.Redis.Set(bg, currentKey(u), "x", time.Minute)
	s.Invalidate(bg, u)
	if n, _ := env.Redis.Exists(bg, currentKey(u)).Result(); n != 0 {
		t.Fatal("not invalidated")
	}
	// A broken pointer, and one to a list that expired, both rank again.
	for _, cur := range []string{"not-a-uuid", uuid.New().String()} {
		env.Redis.Set(bg, currentKey(u), cur, time.Minute)
		p, err := s.ForYou(bg, u, 5, "", 10)
		if err != nil || len(p.Items) != 10 || p.RequestID == cur {
			t.Fatalf("%q: %v %v", cur, p.RequestID, err)
		}
	}
	first, err := s.ForYou(bg, u, 5, "", 10)
	testutil.Must(t, err)
	again, err := s.ForYou(bg, u, 5, "", 10)
	if err != nil || again.RequestID != first.RequestID {
		t.Fatalf("cached list not reused: %s %s %v", first.RequestID, again.RequestID, err)
	}
}

func TestRedisFailures(t *testing.T) {
	env, u := big(t)
	// Redis refusing writes: the first page is served without paging.
	down := hooked(env, testutil.FailRedis("set", "feed:"))
	defer down.Close()
	s := &Service{Store: env.Store, Redis: down}
	if p, err := s.ForYou(bg, u, 5, "", 10); err != nil || len(p.Items) != 10 || p.NextCursor != "" {
		t.Fatalf("for you: %d %q %v", len(p.Items), p.NextCursor, err)
	}
	if p, err := s.ClipsForYou(bg, u, 5, "", 10); err != nil || len(p.Items) != 10 || p.NextCursor != "" {
		t.Fatalf("clips: %d %q %v", len(p.Items), p.NextCursor, err)
	}
	// Reads failing, a list that expired, a corrupt list and a bad cursor.
	gets := hooked(env, testutil.FailRedis("get", "feed:"))
	defer gets.Close()
	ok := &Service{Store: env.Store, Redis: env.Redis}
	broken := &Service{Store: env.Store, Redis: gets}
	req := uuid.New()
	env.Redis.Set(bg, listKey(u, "for_you", req), "nope", time.Minute)
	env.Redis.Set(bg, listKey(u, "clips_for_you", req), "nope", time.Minute)
	cur := req.String() + ":0"
	if _, err := broken.ForYou(bg, u, 5, cur, 10); !errors.Is(err, testutil.ErrRedisInjected) {
		t.Fatal(err)
	}
	if _, err := broken.ClipsForYou(bg, u, 5, cur, 10); !errors.Is(err, testutil.ErrRedisInjected) {
		t.Fatal(err)
	}
	if _, err := ok.ForYou(bg, u, 5, cur, 10); err == nil {
		t.Fatal("corrupt list accepted")
	}
	if _, err := ok.ClipsForYou(bg, u, 5, cur, 10); err == nil {
		t.Fatal("corrupt clip list accepted")
	}
	gone := uuid.New().String() + ":10"
	if p, err := ok.ClipsForYou(bg, u, 5, gone, 10); err != nil || len(p.Items) != 0 {
		t.Fatal(p, err)
	}
	if p, err := ok.Trending(bg, u, 5, gone, 10); err != nil || len(p.Items) != 0 {
		t.Fatal(p, err)
	}
	if _, err := ok.ClipsForYou(bg, u, 5, "nope", 10); !errors.Is(err, ErrBadCursor) {
		t.Fatal(err)
	}
}

func TestStoreFailures(t *testing.T) {
	env := testutil.DB(t)
	testutil.SeedCatalog(t, env.Store) // a small catalog: the first query is widened
	u := uuid.New()
	env.Exec(`INSERT INTO users (id, firebase_uid) VALUES ($1, $2)`, u, "fb-"+u.String())
	svc := func(from int32) *Service { return &Service{Store: failing(env, from), Redis: env.Redis} }
	for from := int32(1); from <= 3; from++ {
		if _, err := svc(from).ForYou(bg, u, 5, "", 10); !errors.Is(err, errDB) {
			t.Errorf("for you, statement %d: %v", from, err)
		}
		if _, err := svc(from).ClipsForYou(bg, u, 5, "", 10); from < 3 && !errors.Is(err, errDB) {
			t.Errorf("clips, statement %d: %v", from, err)
		}
		if _, err := svc(from).Trending(bg, u, 5, "", 10); !errors.Is(err, errDB) {
			t.Errorf("trending, statement %d: %v", from, err)
		}
	}
	for name, call := range map[string]func(*Service) error{
		"following":       func(s *Service) error { _, err := s.Following(bg, u, "", 5); return err },
		"clips following": func(s *Service) error { _, err := s.ClipsFollowing(bg, u, "", 5); return err },
		"channel clips":   func(s *Service) error { _, err := s.ClipsOfChannel(bg, u, testutil.ChannelID, "", 5); return err },
		"saved clips":     func(s *Service) error { _, err := s.SavedClips(bg, u, "", 5); return err },
	} {
		if err := call(svc(1)); !errors.Is(err, errDB) {
			t.Errorf("%s: %v", name, err)
		}
	}
	// Clip cards fail once there are clips to load.
	ids, err := env.Store.ReplaceClips(bg, testutil.VideoIDs[0], []store.ClipDraft{{StartSec: 0, EndSec: 4, FirstCue: 1, LastCue: 2, Title: "Hi", Quality: 0.8}}, "t")
	testutil.Must(t, err)
	env.Exec(`UPDATE clips SET level = 5 WHERE id = $1`, ids[0])
	s := &Service{Store: failing(env, 3), Redis: env.Redis}
	if _, err := s.ClipsForYou(bg, u, 5, "", 10); !errors.Is(err, errDB) {
		t.Errorf("clip cards: %v", err)
	}
}
