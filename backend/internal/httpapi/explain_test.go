package httpapi

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/auth"
	"github.com/solotubeapp/solo-tube/backend/internal/config"
	"github.com/solotubeapp/solo-tube/backend/internal/explain"
	"github.com/solotubeapp/solo-tube/backend/internal/feed"
	"github.com/solotubeapp/solo-tube/backend/internal/ids"
	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// explainLLM is a fake model for AI explain: valid answers, counted calls.
type explainLLM struct {
	first, follow atomic.Int32
	fail          atomic.Bool
	delay         time.Duration
}

func (f *explainLLM) Generate(_ context.Context, r llm.Request) (llm.Response, error) {
	if f.fail.Load() {
		return llm.Response{}, fmt.Errorf("%w: down", llm.ErrTransient)
	}
	time.Sleep(f.delay)
	if strings.Contains(r.Prompt, "The learner's question:") {
		f.follow.Add(1)
		return llm.Response{Text: `{"answer":"Trả lời.","examples":[{"en":"I commute.","tr":"Tôi đi làm."}],"suggestions":["More?"]}`, Model: "fake"}, nil
	}
	n := f.first.Add(1)
	term := "zebra"
	if strings.Contains(r.Prompt, `tapped the word "bye"`) {
		term = "bye"
	}
	return llm.Response{Text: fmt.Sprintf(`{"meaning":"Ý chính %d.","points":[{"term":%q,"kind":"word","explain":"ngựa vằn"}],"tip":"","suggestions":["Give me 2 more examples"]}`, n, term), Model: "fake"}, nil
}

func (f *explainLLM) Embed(context.Context, string, []string, int) ([][]float32, error) {
	return nil, nil
}

// explainServer is the test server with AI explain wired to a fake model.
func explainServer(t *testing.T, e *env, f llm.Client) *httptest.Server {
	log := slog.New(slog.NewTextHandler(tlog{t}, &slog.HandlerOptions{Level: slog.LevelWarn}))
	s := &Server{
		Cfg: config.Config{Env: "dev", PublicCacheMaxAge: 10 * time.Minute}, Store: e.st, Redis: e.rdb,
		Verifier: auth.DevVerifier{}, Log: log, Feed: &feed.Service{Store: e.st, Redis: e.rdb},
		Explain: &explain.Service{Store: e.st, Explainer: &explain.Explainer{LLM: f, Model: "fake", Timeout: 5 * time.Second}},
	}
	srv := httptest.NewServer(s.Router())
	t.Cleanup(srv.Close)
	e.srv = srv
	return srv
}

func setPremium(t *testing.T, e *env, token string) {
	t.Helper()
	var me map[string]any
	if code := e.do("GET", "/v1/me", token, nil, &me); code != 200 {
		t.Fatalf("me: %d", code)
	}
	_, err := e.st.Pool.Exec(context.Background(), `UPDATE users SET premium_until = now() + interval '30 days' WHERE id = $1`, me["id"])
	must(t, err)
}

type explainResp struct {
	ID            string `json:"id"`
	Cue           int    `json:"cue"`
	Sentence      string `json:"sentence"`
	Translation   string `json:"translation"`
	Focus         string `json:"focus"`
	Answer        explain.Answer
	Followups     []explainFollowupOut  `json:"followups"`
	FollowupsLeft int                   `json:"followups_left"`
	Quota         explainQuota          `json:"quota"`
	Error         struct{ Code string } `json:"error"`
}

func explainBody(video string, cue int, key string) map[string]any {
	return map[string]any{"video_id": video, "cue": cue, "idempotency_key": key}
}

func TestExplainGuestRejected(t *testing.T) {
	e := setup(t)
	f := &explainLLM{}
	explainServer(t, e, f)
	var out explainResp
	if code := e.do("POST", "/v1/explain", "dev:anon-1", explainBody("vid00000001", 1, "key-00000001"), &out); code != 403 || out.Error.Code != "sign_in_required" {
		t.Fatalf("guest: %d %+v", code, out.Error)
	}
	if code := e.do("POST", "/v1/explain", "", explainBody("vid00000001", 1, "key-00000001"), nil); code != 401 {
		t.Fatalf("no token: %d", code)
	}
	var q explainQuota
	if code := e.do("GET", "/v1/explain/quota", "dev:anon-1", nil, &q); code != 200 || q.FreeLeft != 5 {
		t.Fatalf("guest quota: %d %+v", code, q)
	}
	if f.first.Load() != 0 {
		t.Fatal("guest request reached the model")
	}
}

func TestExplainValidation(t *testing.T) {
	e := setup(t)
	explainServer(t, e, &explainLLM{})
	const alice = "dev:alice"
	for name, body := range map[string]map[string]any{
		"bad video":   explainBody("nope", 1, "key-00000001"),
		"bad key":     explainBody("vid00000001", 1, "short"),
		"no line":     {"video_id": "vid00000001", "idempotency_key": "key-00000001"},
		"both":        {"video_id": "vid00000001", "cue": 1, "at": 0.5, "idempotency_key": "key-00000001"},
		"bad lang":    {"video_id": "vid00000001", "cue": 1, "lang": "xx", "idempotency_key": "key-00000001"},
		"extra field": {"video_id": "vid00000001", "cue": 1, "idempotency_key": "key-00000001", "x": 1},
	} {
		if code := e.do("POST", "/v1/explain", alice, body, nil); code != 400 {
			t.Errorf("%s: %d, want 400", name, code)
		}
	}
	if code := e.do("POST", "/v1/explain", alice, explainBody("vid00000001", 9, "key-00000001"), nil); code != 404 {
		t.Errorf("unknown cue: %d", code)
	}
	if code := e.do("POST", "/v1/explain", alice, explainBody("vidXXXXXXXX", 1, "key-00000001"), nil); code != 404 {
		t.Errorf("unknown video: %d", code)
	}
}

// Free: 5 lifetime uses; retries and re-opening the same line never count twice;
// the shared first answer is generated once for everybody.
func TestExplainFreeLifetimeAndCache(t *testing.T) {
	e := setup(t)
	f := &explainLLM{}
	explainServer(t, e, f)
	const alice, bob = "dev:alice", "dev:bob"
	var out explainResp
	if code := e.do("POST", "/v1/explain", alice, explainBody("vid00000001", 1, "key-a-0001"), &out); code != 200 {
		t.Fatalf("first: %d %+v", code, out.Error)
	}
	if out.Sentence != "Hello zebra." || out.Translation != "Chào ngựa vằn." || out.Answer.Meaning == "" || out.FollowupsLeft != 2 {
		t.Fatalf("answer: %+v", out)
	}
	if q := out.Quota; q.Premium || q.FreeUsed != 1 || q.FreeLeft != 4 {
		t.Fatalf("quota after 1: %+v", q)
	}
	id := out.ID
	// Retry with the same key: same session, not counted.
	if code := e.do("POST", "/v1/explain", alice, explainBody("vid00000001", 1, "key-a-0001"), &out); code != 200 || out.ID != id || out.Quota.FreeUsed != 1 {
		t.Fatalf("retry: %d id=%s used=%d", code, out.ID, out.Quota.FreeUsed)
	}
	// Same line again with a new key (and by time instead of cue): same session.
	body := map[string]any{"video_id": "vid00000001", "at": 0.1, "idempotency_key": "key-a-0002"}
	if code := e.do("POST", "/v1/explain", alice, body, &out); code != 200 || out.ID != id || out.Quota.FreeUsed != 1 {
		t.Fatalf("reopen: %d id=%s used=%d", code, out.ID, out.Quota.FreeUsed)
	}
	// Bob asks the same line: served from the shared cache, counted for Bob only.
	if code := e.do("POST", "/v1/explain", bob, explainBody("vid00000001", 1, "key-b-0001"), &out); code != 200 || out.ID == id || out.Quota.FreeUsed != 1 {
		t.Fatalf("bob: %d %+v", code, out)
	}
	if n := f.first.Load(); n != 1 {
		t.Fatalf("model calls = %d, want 1 (shared cache)", n)
	}
	// Alice uses 4 more lines (2 videos x 2 cues, + a focus word).
	keys := 0
	use := func(video string, cue int, focus string) (int, explainResp) {
		keys++
		var r explainResp
		b := explainBody(video, cue, fmt.Sprintf("key-a-%04d", 100+keys))
		if focus != "" {
			b["focus"] = focus
		}
		return e.do("POST", "/v1/explain", alice, b, &r), r
	}
	for _, c := range []struct {
		v     string
		cue   int
		focus string
	}{{"vid00000001", 2, ""}, {"vid00000002", 1, ""}, {"vid00000002", 2, ""}, {"vid00000001", 2, "Bye"}} {
		code, r := use(c.v, c.cue, c.focus)
		if code != 200 {
			t.Fatalf("%v: %d %+v", c, code, r.Error)
		}
		out = r
	}
	if out.Quota.FreeLeft != 0 || out.Quota.FreeUsed != 5 || out.Focus != "bye" {
		t.Fatalf("after 5: %+v focus=%q", out.Quota, out.Focus)
	}
	// Sixth line: refused, nothing generated.
	before := f.first.Load()
	if code, r := use("vid00000003", 1, ""); code != 403 || r.Error.Code != "explain_limit" {
		t.Fatalf("sixth: %d %+v", code, r.Error)
	}
	if f.first.Load() != before {
		t.Fatal("model called after the limit")
	}
	// Already explained lines still open for free.
	if code, _ := use("vid00000001", 1, ""); code != 200 {
		t.Fatalf("reopen after limit: %d", code)
	}
	var q explainQuota
	if code := e.do("GET", "/v1/explain/quota", alice, nil, &q); code != 200 || q.FreeLeft != 0 || q.FreeUsed != 5 {
		t.Fatalf("quota: %d %+v", code, q)
	}
}

// A focused request reuses the shared sentence answer when it already explains the word.
func TestExplainFocusReusesSentenceAnswer(t *testing.T) {
	e := setup(t)
	f := &explainLLM{}
	explainServer(t, e, f)
	var out explainResp
	if code := e.do("POST", "/v1/explain", "dev:alice", explainBody("vid00000001", 1, "key-a-0001"), &out); code != 200 {
		t.Fatal(code)
	}
	b := explainBody("vid00000001", 1, "key-b-0001")
	b["focus"] = "zebra."
	if code := e.do("POST", "/v1/explain", "dev:bob", b, &out); code != 200 || out.Focus != "zebra" {
		t.Fatalf("focus: %d %+v", code, out)
	}
	if n := f.first.Load(); n != 1 {
		t.Fatalf("model calls = %d, want 1 (sentence answer covers 'zebra')", n)
	}
	b = explainBody("vid00000001", 2, "key-b-0002")
	b["focus"] = "bye"
	if code := e.do("POST", "/v1/explain", "dev:bob", b, &out); code != 200 || out.Answer.Points[0].Term != "bye" {
		t.Fatalf("new focus: %d %+v", code, out.Answer)
	}
}

// Concurrent first requests for one line from many learners: one model call, and
// one learner's concurrent retries count once.
func TestExplainConcurrent(t *testing.T) {
	e := setup(t)
	f := &explainLLM{delay: 150 * time.Millisecond}
	explainServer(t, e, f)
	var wg sync.WaitGroup
	codes := make([]int, 8)
	for i := range codes {
		wg.Add(1)
		go func() {
			defer wg.Done()
			user := fmt.Sprintf("dev:user%d", i%4) // 4 users, each sending the same request twice
			codes[i] = e.do("POST", "/v1/explain", user, explainBody("vid00000001", 1, fmt.Sprintf("key-%d-0001", i%4)), nil)
		}()
	}
	wg.Wait()
	for i, c := range codes {
		if c != 200 {
			t.Fatalf("request %d: %d", i, c)
		}
	}
	if n := f.first.Load(); n != 1 {
		t.Fatalf("model calls = %d, want 1", n)
	}
	for u := range 4 {
		var q explainQuota
		e.do("GET", "/v1/explain/quota", fmt.Sprintf("dev:user%d", u), nil, &q)
		if q.FreeUsed != 1 {
			t.Fatalf("user%d used %d, want 1", u, q.FreeUsed)
		}
	}
}

func TestExplainFollowups(t *testing.T) {
	e := setup(t)
	f := &explainLLM{}
	explainServer(t, e, f)
	const alice = "dev:alice"
	var out explainResp
	if code := e.do("POST", "/v1/explain", alice, explainBody("vid00000001", 1, "key-a-0001"), &out); code != 200 {
		t.Fatal(code)
	}
	id := out.ID
	ask := func(user, q, key string) (int, explainResp) {
		var r explainResp
		code := e.do("POST", "/v1/explain/"+id+"/followup", user, map[string]any{"question": q, "idempotency_key": key}, &r)
		return code, r
	}
	if code, r := ask(alice, "  Give me   2 more examples ", "fq-000001"); code != 200 || len(r.Followups) != 1 || r.Followups[0].Question != "Give me 2 more examples" || r.FollowupsLeft != 1 {
		t.Fatalf("first follow-up: %d %+v", code, r)
	}
	// Retry: stored once, the model is not called again.
	if code, r := ask(alice, "Give me 2 more examples", "fq-000001"); code != 200 || len(r.Followups) != 1 {
		t.Fatalf("retry: %d %+v", code, r)
	}
	if f.follow.Load() != 1 {
		t.Fatalf("follow-up model calls = %d, want 1", f.follow.Load())
	}
	if code, r := ask(alice, "How do I pronounce it?", "fq-000002"); code != 200 || len(r.Followups) != 2 || r.FollowupsLeft != 0 || r.Quota.FreeUsed != 1 {
		t.Fatalf("second: %d %+v", code, r)
	}
	if code, r := ask(alice, "One more?", "fq-000003"); code != 403 || r.Error.Code != "followup_limit" {
		t.Fatalf("third: %d %+v", code, r.Error)
	}
	if f.follow.Load() != 2 {
		t.Fatalf("model called past the limit: %d", f.follow.Load())
	}
	// Follow-ups are private to the learner.
	if code, _ := ask("dev:bob", "Hi?", "fq-b00001"); code != 404 {
		t.Fatalf("other user: %d", code)
	}
	if code, _ := ask(alice, strings.Repeat("a", 301), "fq-000004"); code != 400 {
		t.Fatalf("long question: %d", code)
	}
	if code := e.do("POST", "/v1/explain/not-a-uuid/followup", alice, map[string]any{"question": "x", "idempotency_key": "fq-000005"}, nil); code != 400 {
		t.Fatalf("bad id: %d", code)
	}
	// Re-opening returns the follow-ups too.
	if code := e.do("POST", "/v1/explain", alice, explainBody("vid00000001", 1, "key-a-0009"), &out); code != 200 || len(out.Followups) != 2 || out.Followups[1].Answer.Answer == "" {
		t.Fatalf("reopen: %d %+v", code, out.Followups)
	}
}

func TestExplainPremium(t *testing.T) {
	e := setup(t)
	f := &explainLLM{}
	explainServer(t, e, f)
	const pam = "dev:pam"
	setPremium(t, e, pam)
	var out explainResp
	if code := e.do("POST", "/v1/explain", pam, explainBody("vid00000001", 1, "key-p-0001"), &out); code != 200 || !out.Quota.Premium || out.Quota.FreeUsed != 0 || out.FollowupsLeft != ExplainPremiumFollowups {
		t.Fatalf("premium: %d %+v", code, out)
	}
	// Hidden daily cap: pretend 100 sessions today.
	var uid string
	must(t, e.st.Pool.QueryRow(context.Background(), `SELECT user_id::text FROM explain_sessions LIMIT 1`).Scan(&uid))
	_, err := e.st.Pool.Exec(context.Background(), `
		INSERT INTO explain_sessions (id, user_id, idempotency_key, video_id, cue_id, focus, lang, sentence, answer, free)
		SELECT gen_random_uuid(), $1, 'bulk-' || g, 'vid00000003', g, '', 'vi', 's', '{}', false FROM generate_series(100, 198) g`, uid)
	must(t, err)
	var r explainResp
	if code := e.do("POST", "/v1/explain", pam, explainBody("vid00000002", 1, "key-p-0002"), &r); code != 429 || r.Error.Code != "explain_daily_cap" {
		t.Fatalf("cap: %d %+v", code, r.Error)
	}
}

func TestExplainModelDown(t *testing.T) {
	e := setup(t)
	f := &explainLLM{}
	f.fail.Store(true)
	explainServer(t, e, f)
	var r explainResp
	if code := e.do("POST", "/v1/explain", "dev:alice", explainBody("vid00000001", 1, "key-a-0001"), &r); code != 503 || r.Error.Code != "explain_unavailable" {
		t.Fatalf("down: %d %+v", code, r.Error)
	}
	var q explainQuota
	e.do("GET", "/v1/explain/quota", "dev:alice", nil, &q)
	if q.FreeUsed != 0 {
		t.Fatal("a failed explanation used a free use")
	}
}

// ---------------------------------------------------------------- store

func TestExplainStoreLimitAtomic(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	uid, err := e.st.UpsertUser(ctx, store.Identity{FirebaseUID: "u1", Provider: "google.com"})
	must(t, err)
	var wg sync.WaitGroup
	var ok, limited atomic.Int32
	for i := range 12 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			_, created, err := e.st.CreateExplainSession(ctx, store.ExplainSession{
				ID: ids.New(), UserID: uid, IdempotencyKey: fmt.Sprintf("k%d", i), VideoID: "vid00000001", CueID: i, Lang: "vi",
				Sentence: "s", Answer: json.RawMessage(`{}`), Free: true,
			}, 5)
			switch {
			case err == nil && created:
				ok.Add(1)
			case errors.Is(err, store.ErrExplainLimit):
				limited.Add(1)
			default:
				t.Errorf("create: %v created=%v", err, created)
			}
		}()
	}
	wg.Wait()
	used, err := e.st.ExplainFreeUsed(ctx, uid)
	must(t, err)
	if ok.Load() != 5 || limited.Load() != 7 || used != 5 {
		t.Fatalf("ok=%d limited=%d used=%d", ok.Load(), limited.Load(), used)
	}
	var sessions int
	must(t, e.st.Pool.QueryRow(ctx, `SELECT count(*) FROM explain_sessions WHERE user_id = $1`, uid).Scan(&sessions))
	if sessions != 5 {
		t.Fatalf("sessions = %d, want 5 (refused ones rolled back)", sessions)
	}
}

func TestExplainCacheStaleLine(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	k := store.ExplainKey{VideoID: "vid00000001", CueID: 1, Lang: "vi", PromptVersion: "X1"}
	a, err := e.st.PutExplainCache(ctx, store.ExplainCached{ExplainKey: k, Sentence: "old", Answer: json.RawMessage(`{"meaning":"a"}`), Model: "m"})
	must(t, err)
	b, err := e.st.PutExplainCache(ctx, store.ExplainCached{ExplainKey: k, Sentence: "old", Answer: json.RawMessage(`{"meaning":"b"}`), Model: "m"})
	must(t, err)
	if string(b.Answer) != string(a.Answer) {
		t.Fatalf("second writer must get the first answer: %s", b.Answer)
	}
	c, err := e.st.PutExplainCache(ctx, store.ExplainCached{ExplainKey: k, Sentence: "new", Answer: json.RawMessage(`{"meaning": "c"}`), Model: "m"})
	must(t, err)
	if c.Sentence != "new" || !strings.Contains(string(c.Answer), `"c"`) {
		t.Fatalf("changed line must replace the answer: %+v", c)
	}
	m, err := e.st.ExplainCachedSentences(ctx, "vid00000001", "vi", "X1")
	must(t, err)
	if m[1] != "new" {
		t.Fatalf("cached sentences = %v", m)
	}
}

// explain-batch over the database: fills every explainable line once, resumes, and
// the export builds the static file from it.
func TestExplainBatchVideo(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	score := float32(1)
	must(t, e.st.SaveTrack(ctx, store.Track{VideoID: "vid00000002", Lang: "en", Kind: "original", Source: "stt", ModelVersion: "t",
		Cues: json.RawMessage(`[{"i":1,"s":0,"e":2,"t":"Hello there zebra friend."},{"i":2,"s":2,"e":4,"t":"Bye."},{"i":3,"s":4,"e":6,"t":"See you all next time."}]`), CueCount: 3,
		QAScore: &score, QAIssues: json.RawMessage(`[]`), Status: "published"}))
	f := &explainLLM{}
	svc := &explain.Service{Store: e.st, Explainer: &explain.Explainer{LLM: f, Model: "fake"}}
	st, err := svc.BatchVideo(ctx, "vid00000002", explain.BatchOptions{Lang: "vi", BatchSize: 1, Concurrency: 2})
	must(t, err)
	if st.Lines != 2 || st.Generated != 2 || st.Failed != 0 {
		t.Fatalf("stats = %+v", st)
	}
	st, err = svc.BatchVideo(ctx, "vid00000002", explain.BatchOptions{Lang: "vi"})
	must(t, err)
	if st.Cached != 2 || st.Generated != 0 || f.first.Load() != 2 {
		t.Fatalf("resume: %+v calls=%d", st, f.first.Load())
	}
	rows, err := e.st.ExplainCacheForVideo(ctx, "vid00000002", "vi", explain.PromptVersion)
	must(t, err)
	in, err := svc.LoadVideo(ctx, "vid00000002", "vi")
	must(t, err)
	sf, err := explain.StaticFromCache("vid00000002", "vi", in.Lines, rows)
	must(t, err)
	if len(sf.Items) != 2 || sf.Items[1].ID != 3 || sf.Items[1].Start != 4 || sf.Items[0].Answer.Meaning == "" {
		t.Fatalf("static = %+v", sf)
	}
	// Live requests are now served from the batch's answers.
	explainServer(t, e, f)
	var out explainResp
	if code := e.do("POST", "/v1/explain", "dev:alice", explainBody("vid00000002", 3, "key-a-0001"), &out); code != 200 || f.first.Load() != 2 {
		t.Fatalf("live after batch: %d calls=%d", code, f.first.Load())
	}
}

// ---------------------------------------------------------------- dictation

func TestDictation(t *testing.T) {
	e := setup(t)
	const alice = "dev:anon-alice" // guests can do dictation
	today := time.Now().UTC().Format(time.DateOnly)
	type day struct {
		Day     string
		Used    int
		Limit   int
		Premium bool
		Error   struct{ Code string }
	}
	var d day
	if code := e.do("GET", "/v1/dictation/today?day="+today, alice, nil, &d); code != 200 || d.Used != 0 || d.Limit != 5 {
		t.Fatalf("today: %d %+v", code, d)
	}
	done := func(key string) (int, day) {
		var r day
		return e.do("POST", "/v1/dictation/done", alice, map[string]any{"day": today, "key": key, "correct": 8, "total": 10}, &r), r
	}
	for i := 1; i <= 5; i++ {
		if code, r := done(fmt.Sprintf("vid00000001:%d", i)); code != 200 || r.Used != i {
			t.Fatalf("done %d: %d %+v", i, code, r)
		}
	}
	if code, r := done("vid00000001:3"); code != 200 || r.Used != 5 {
		t.Fatalf("resend: %d %+v", code, r)
	}
	if code, r := done("vid00000001:6"); code != 403 || r.Error.Code != "dictation_limit" {
		t.Fatalf("sixth: %d %+v", code, r)
	}
	for name, body := range map[string]map[string]any{
		"bad key":   {"day": today, "key": "nope", "correct": 1, "total": 1},
		"old day":   {"day": "2020-01-01", "key": "vid00000001:1", "correct": 1, "total": 1},
		"bad score": {"day": today, "key": "vid00000001:1", "correct": 5, "total": 1},
	} {
		if code := e.do("POST", "/v1/dictation/done", alice, body, nil); code != 400 {
			t.Errorf("%s: %d", name, code)
		}
	}
	if code := e.do("GET", "/v1/dictation/today?day=bad", alice, nil, nil); code != 400 {
		t.Errorf("bad day: %d", code)
	}
	// Premium: unlimited.
	const pam = "dev:pam"
	setPremium(t, e, pam)
	for i := 1; i <= 7; i++ {
		var r day
		if code := e.do("POST", "/v1/dictation/done", pam, map[string]any{"day": today, "key": fmt.Sprintf("vid00000002:%d", i), "correct": 1, "total": 1}, &r); code != 200 || !r.Premium || r.Limit != 0 {
			t.Fatalf("premium %d: %d %+v", i, code, r)
		}
	}
	// Sources: recently watched videos.
	if code := e.do("PUT", "/v1/videos/vid00000002/progress", alice, map[string]any{"position_sec": 60, "duration_sec": 300}, nil); code != 204 && code != 200 {
		t.Fatalf("progress: %d", code)
	}
	var src struct {
		Items []struct{ ID string }
	}
	if code := e.do("GET", "/v1/dictation/sources", alice, nil, &src); code != 200 || len(src.Items) != 1 || src.Items[0].ID != "vid00000002" {
		t.Fatalf("sources: %d %+v", code, src)
	}
}

// Signing in on a device that had a guest session keeps today's dictation count.
func TestDictationMerge(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	guest, err := e.st.UpsertUser(ctx, store.Identity{FirebaseUID: "g1", Anonymous: true, Provider: "anonymous"})
	must(t, err)
	acct, err := e.st.UpsertUser(ctx, store.Identity{FirebaseUID: "a1", Provider: "google.com"})
	must(t, err)
	day := time.Now().UTC().Truncate(24 * time.Hour)
	for i := range 3 {
		_, err := e.st.RecordDictation(ctx, guest, day, fmt.Sprintf("vid00000001:%d", i), 1, 1, 5)
		must(t, err)
	}
	_, err = e.st.RecordDictation(ctx, acct, day, "vid00000001:0", 1, 1, 5)
	must(t, err)
	must(t, e.st.MergeUsers(ctx, guest, acct))
	n, err := e.st.DictationUsed(ctx, acct, day)
	must(t, err)
	if n != 3 {
		t.Fatalf("after merge used = %d, want 3", n)
	}
}
