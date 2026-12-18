package httpapi

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/redis/go-redis/v9"

	"github.com/solotubeapp/solo-tube/backend/internal/auth"
	"github.com/solotubeapp/solo-tube/backend/internal/config"
	"github.com/solotubeapp/solo-tube/backend/internal/db"
	"github.com/solotubeapp/solo-tube/backend/internal/dict"
	"github.com/solotubeapp/solo-tube/backend/internal/feed"
	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// Integration tests against a real Postgres (with pgvector) and Redis.
//
//	TEST_DATABASE_URL=postgres://solotube:solotube@localhost:5432/solotube_test?sslmode=disable \
//	TEST_REDIS_URL=redis://localhost:6379/15 go test ./internal/httpapi/
//
// The schema is dropped and recreated on every run.

type noLLM struct{}

func (noLLM) Generate(context.Context, llm.Request) (llm.Response, error) {
	return llm.Response{Text: `[{"form":"zebra","is_word":true,"lemma":"zebra","pos":"noun","ipa_us":"/ˈziːbrə/","ipa_uk":"/ˈzebrə/","meaning":"ngựa vằn","definition":"Loài ngựa sọc.","tip":"Mỹ đọc ZEE-bruh, Anh đọc ZEB-ruh."}]`, Model: "fake"}, nil
}
func (noLLM) Embed(context.Context, string, []string, int) ([][]float32, error) { return nil, nil }

// tlog sends server logs to the test log (shown on failure or with -v).
type tlog struct{ t *testing.T }

func (w tlog) Write(p []byte) (int, error) { w.t.Log(string(bytes.TrimSpace(p))); return len(p), nil }

type env struct {
	t   *testing.T
	srv *httptest.Server
	st  *store.Store
	rdb *redis.Client
	api *Server
}

func setup(t *testing.T) *env {
	dbURL, redisURL := os.Getenv("TEST_DATABASE_URL"), os.Getenv("TEST_REDIS_URL")
	if dbURL == "" || redisURL == "" {
		t.Skip("TEST_DATABASE_URL / TEST_REDIS_URL not set")
	}
	ctx := context.Background()
	reset, err := pgx.Connect(ctx, dbURL)
	if err != nil {
		t.Fatal(err)
	}
	_, err = reset.Exec(ctx, `DROP SCHEMA public CASCADE; CREATE SCHEMA public;`)
	reset.Close(ctx)
	must(t, err)
	if err := db.Migrate(ctx, dbURL); err != nil {
		t.Fatal(err)
	}
	pool, err := db.Open(ctx, dbURL)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(pool.Close)
	ropt, _ := redis.ParseURL(redisURL)
	rdb := redis.NewClient(ropt)
	rdb.FlushDB(ctx)
	t.Cleanup(func() { rdb.Close() })
	st := store.New(pool)
	seed(t, st)
	log := slog.New(slog.NewTextHandler(tlog{t}, &slog.HandlerOptions{Level: slog.LevelWarn}))
	s := &Server{
		Cfg: config.Config{Env: "dev", PublicCacheMaxAge: 10 * time.Minute, EdgeToken: "edge-secret"}, Store: st, Redis: rdb,
		Verifier: auth.DevVerifier{}, Log: log, Feed: &feed.Service{Store: st, Redis: rdb},
		Dict: &dict.Service{Store: st, LLM: noLLM{}, Model: "fake", Redis: rdb},
	}
	srv := httptest.NewServer(s.Router())
	t.Cleanup(srv.Close)
	return &env{t: t, srv: srv, st: st, rdb: rdb, api: s}
}

func seed(t *testing.T, st *store.Store) {
	ctx := context.Background()
	topic := int16(2)
	must(t, st.UpsertChannel(ctx, store.Channel{ID: "UCtest00000000000000000a", Title: "Test Channel", DefaultTopicID: &topic}))
	for i, id := range []string{"vid00000001", "vid00000002", "vid00000003"} {
		_, err := st.UpsertVideoMeta(ctx, store.VideoMeta{ID: id, ChannelID: "UCtest00000000000000000a", Title: "Video " + id,
			PublishedAt: time.Now().Add(-time.Duration(i) * time.Hour), DurationSec: 300}, "transcribed", "")
		must(t, err)
		emb := make([]float32, 768)
		emb[i] = 1
		must(t, st.SaveAnalysis(ctx, id, store.VideoAnalysis{Level: 5 + float32(i)/2, CEFR: "B1", WPM: 140,
			Features: map[string]any{}, Topics: map[int16]float32{2: 1}, Tags: map[string]float32{}, Embedding: emb}))
		score := float32(1)
		must(t, st.SaveTrack(ctx, store.Track{VideoID: id, Lang: "en", Kind: "original", Source: "stt", ModelVersion: "t",
			Cues: json.RawMessage(`[{"i":1,"s":0,"e":2,"t":"Hello zebra."},{"i":2,"s":2,"e":4,"t":"Bye now."}]`), CueCount: 2,
			QAScore: &score, QAIssues: json.RawMessage(`[]`), Status: "published"}))
		must(t, st.SaveTrack(ctx, store.Track{VideoID: id, Lang: "vi", Kind: "translation", Source: "llm", ModelVersion: "t",
			Cues: json.RawMessage(`[{"i":1,"t":"Chào ngựa vằn."},{"i":2,"t":"Tạm biệt."}]`), CueCount: 2,
			QAScore: &score, QAIssues: json.RawMessage(`[]`), Status: "published"}))
		must(t, st.SetVideoStatus(ctx, id, "ready", ""))
	}
}

func must(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

func (e *env) do(method, path, token string, body any, out any) int {
	e.t.Helper()
	return e.doFrom(testDevice, method, path, token, body, out)
}

// testDevice is the X-Device-Id the tests' requests carry (Premium needs a device).
const testDevice = "test-device"

// doFrom is do from a given device (X-Device-Id; "" sends none).
func (e *env) doFrom(device, method, path, token string, body any, out any) int {
	e.t.Helper()
	var rd io.Reader
	if body != nil {
		b, _ := json.Marshal(body)
		rd = bytes.NewReader(b)
	}
	req, _ := http.NewRequest(method, e.srv.URL+path, rd)
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	req.Header.Set("Content-Type", "application/json")
	if device != "" {
		req.Header.Set("X-Device-Id", device)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		e.t.Fatal(err)
	}
	defer resp.Body.Close()
	raw, _ := io.ReadAll(resp.Body)
	if out != nil && len(raw) > 0 {
		if err := json.Unmarshal(raw, out); err != nil {
			e.t.Fatalf("%s %s: decode %q: %v", method, path, raw, err)
		}
	}
	return resp.StatusCode
}

func TestAPIFlow(t *testing.T) {
	e := setup(t)
	const alice = "dev:alice"

	if code := e.do("GET", "/v1/me", "", nil, nil); code != 401 {
		t.Fatalf("no token: %d", code)
	}
	var me map[string]any
	if code := e.do("PATCH", "/v1/me", alice, map[string]any{"native_lang": "vi", "level": 5, "topics": []int{2, 3, 9}, "onboarded": true}, &me); code != 200 {
		t.Fatalf("patch me: %d %v", code, me)
	}
	if me["onboarded_at"] == nil || me["level"].(float64) != 5 {
		t.Fatalf("profile not saved: %v", me)
	}
	if code := e.do("PATCH", "/v1/me", alice, map[string]any{"topics": []int{2}}, nil); code != 400 {
		t.Fatalf("1 topic accepted: %d", code)
	}
	if code := e.do("PATCH", "/v1/me", alice, map[string]any{"native_lang": "fr"}, nil); code != 400 {
		t.Fatalf("inactive language accepted: %d", code)
	}

	var page struct {
		Items []struct {
			ID      string `json:"id"`
			Channel struct {
				Title string `json:"title"`
			} `json:"channel"`
		} `json:"items"`
	}
	if code := e.do("GET", "/v1/feed/for_you", alice, nil, &page); code != 200 || len(page.Items) != 3 {
		t.Fatalf("for you: %d %+v", code, page)
	}
	if page.Items[0].Channel.Title != "Test Channel" {
		t.Fatalf("card missing channel: %+v", page.Items[0])
	}
	if code := e.do("GET", "/v1/feed/following", alice, nil, &page); code != 200 || len(page.Items) != 0 {
		t.Fatalf("following before follow: %d %+v", code, page)
	}
	if code := e.do("PUT", "/v1/channels/UCtest00000000000000000a/follow", alice, nil, nil); code != 204 {
		t.Fatalf("follow: %d", code)
	}
	if code := e.do("GET", "/v1/feed/following", alice, nil, &page); code != 200 || len(page.Items) != 3 {
		t.Fatalf("following after follow: %d %+v", code, page)
	}
	if code := e.do("GET", "/v1/feed/nope", alice, nil, nil); code != 404 {
		t.Fatalf("unknown tab: %d", code)
	}

	var subs struct {
		Cues []struct {
			I  int    `json:"i"`
			EN string `json:"en"`
			TR string `json:"tr"`
		} `json:"cues"`
	}
	if code := e.do("GET", "/v1/videos/vid00000001/subtitles?lang=vi", "", nil, &subs); code != 200 || len(subs.Cues) != 2 || subs.Cues[0].TR != "Chào ngựa vằn." {
		t.Fatalf("subtitles: %d %+v", code, subs)
	}
	if code := e.do("GET", "/v1/videos/zzzzzzzzzzz/subtitles?lang=vi", "", nil, nil); code != 404 {
		t.Fatalf("missing subtitles: %d", code)
	}

	if code := e.do("PUT", "/v1/videos/vid00000001/progress", alice, map[string]any{"position_sec": 120, "duration_sec": 300}, nil); code != 204 {
		t.Fatalf("progress: %d", code)
	}
	var cont struct {
		Item *struct {
			ID          string  `json:"id"`
			PositionSec float64 `json:"position_sec"`
		} `json:"item"`
	}
	if code := e.do("GET", "/v1/continue", alice, nil, &cont); code != 200 || cont.Item == nil || cont.Item.ID != "vid00000001" {
		t.Fatalf("continue: %d %+v", code, cont)
	}

	var entry map[string]any
	if code := e.do("GET", "/v1/dictionary/Zebra", alice, nil, &entry); code != 200 || entry["meaning"] != "ngựa vằn" {
		t.Fatalf("dictionary: %d %v", code, entry)
	}
	if code := e.do("GET", "/v1/dictionary/12345", alice, nil, nil); code != 400 {
		t.Fatalf("junk word: %d", code)
	}

	var settings map[string]any
	if code := e.do("PATCH", "/v1/me/settings", alice, map[string]any{"sub_native": false, "rate": 0.75}, &settings); code != 200 || settings["rate"] != 0.75 {
		t.Fatalf("settings: %d %v", code, settings)
	}
	if code := e.do("PATCH", "/v1/me/settings", alice, map[string]any{"evil": "x"}, nil); code != 400 {
		t.Fatalf("unknown setting accepted: %d", code)
	}

	ev := map[string]any{"batch_id": "0190a3c4-0000-7000-8000-000000000001", "events": []map[string]any{{
		"event_id": "01a2895a-a1de-73b9-89f0-8cfd6fef56a5", "type": "video_start", "video_id": "vid00000001",
		"client_ts": time.Now().UTC().Format(time.RFC3339)}}}
	var acc map[string]int
	if code := e.do("POST", "/v1/events", alice, ev, &acc); code != 200 || acc["accepted"] != 1 {
		t.Fatalf("events: %d %v", code, acc)
	}
	if code := e.do("POST", "/v1/events", alice, ev, &acc); code != 200 || acc["accepted"] != 0 {
		t.Fatalf("duplicate event accepted: %d %v", code, acc)
	}

	// Guest -> account merge keeps the guest's progress.
	const guest = "dev:anon-1"
	e.do("PATCH", "/v1/me", guest, map[string]any{"level": 3, "topics": []int{1, 2, 3}, "onboarded": true}, nil)
	e.do("PUT", "/v1/videos/vid00000002/progress", guest, map[string]any{"position_sec": 60, "duration_sec": 300}, nil)
	var gme map[string]any
	e.do("GET", "/v1/me", guest, nil, &gme)
	if code := e.do("POST", "/v1/me/merge", "dev:bob", map[string]any{"guest_token": guest}, nil); code != 204 && code != 200 {
		t.Fatalf("merge: %d", code)
	}
	if code := e.do("GET", "/v1/continue", "dev:bob", nil, &cont); code != 200 || cont.Item == nil || cont.Item.ID != "vid00000002" {
		t.Fatalf("merged progress missing: %d %+v", code, cont)
	}

	if code := e.do("DELETE", "/v1/me", alice, nil, nil); code != 204 {
		t.Fatalf("delete: %d", code)
	}
}

func TestEdgeFlow(t *testing.T) {
	e := setup(t)
	if code := e.do("POST", "/internal/edge/lease", "wrong", map[string]string{"agent": "a"}, nil); code != 401 {
		t.Fatalf("bad edge token: %d", code)
	}
	if code := e.do("POST", "/internal/edge/lease", "edge-secret", map[string]string{"agent": "a"}, nil); code != 204 {
		t.Fatalf("empty queue: %d", code)
	}
	ctx := context.Background()
	_, err := e.st.UpsertVideoMeta(ctx, store.VideoMeta{ID: "vidqueued01", ChannelID: "UCtest00000000000000000a", Title: "Q",
		PublishedAt: time.Now(), DurationSec: 200}, "discovered", "")
	must(t, err)
	must(t, e.st.QueueVideo(ctx, "vidqueued01", 10))
	var job store.LeasedVideo
	if code := e.do("POST", "/internal/edge/lease", "edge-secret", map[string]string{"agent": "a"}, &job); code != 200 || job.ID != "vidqueued01" {
		t.Fatalf("lease: %d %+v", code, job)
	}
	// A second agent must not get the same job while the lease is held.
	if code := e.do("POST", "/internal/edge/lease", "edge-secret", map[string]string{"agent": "b"}, nil); code != 204 {
		t.Fatalf("double lease: %d", code)
	}
	if code := e.do("POST", "/internal/edge/jobs/vidqueued01/fail", "edge-secret", map[string]any{"agent": "b", "reason": "x"}, nil); code != 409 {
		t.Fatalf("fail by non-owner: %d", code)
	}
	if code := e.do("POST", "/internal/edge/jobs/vidqueued01/fail", "edge-secret", map[string]any{"agent": "a", "reason": "Short", "permanent": true}, nil); code != 204 {
		t.Fatalf("fail: %d", code)
	}
	if code := e.do("POST", "/internal/edge/lease", "edge-secret", map[string]string{"agent": "a"}, nil); code != 204 {
		t.Fatalf("rejected job leased again: %d", code)
	}
}
