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
	// A word of a line already explained is the same use.
	if out.Quota.FreeLeft != 1 || out.Quota.FreeUsed != 4 || out.Focus != "bye" {
		t.Fatalf("after 4 lines + a word: %+v focus=%q", out.Quota, out.Focus)
	}
	if code, r := use("vid00000003", 1, ""); code != 200 || r.Quota.FreeLeft != 0 || r.Quota.FreeUsed != 5 {
		t.Fatalf("fifth line: %d %+v", code, r.Quota)
	}
	// Sixth line: refused, nothing generated.
	before := f.first.Load()
	if code, r := use("vid00000003", 2, ""); code != 403 || r.Error.Code != "explain_limit" {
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

// One Free use = one line + its follow-ups, whatever word was tapped: asking about
// another word of the same line reuses the session (its answer is generated or taken
// from the shared cache, never charged), and follow-ups are counted per line.
func TestExplainOneUsePerSentence(t *testing.T) {
	e := setup(t)
	f := &explainLLM{}
	explainServer(t, e, f)
	const alice = "dev:alice"
	ask := func(focus, key string) explainResp {
		t.Helper()
		b := explainBody("vid00000002", 2, key)
		b["focus"] = focus
		var r explainResp
		if code := e.do("POST", "/v1/explain", alice, b, &r); code != 200 {
			t.Fatalf("focus %q: %d %+v", focus, code, r.Error)
		}
		return r
	}
	first := ask("now", "key-s-0001")
	if first.Quota.FreeUsed != 1 || first.Focus != "now" {
		t.Fatalf("first: %+v focus=%q", first.Quota, first.Focus)
	}
	calls := f.first.Load()
	bye := ask("Bye", "key-s-0002")
	if bye.ID != first.ID || bye.Quota.FreeUsed != 1 || bye.Focus != "bye" || bye.Answer.Points[0].Term != "bye" {
		t.Fatalf("another word: id %s vs %s, %+v focus=%q answer=%+v", bye.ID, first.ID, bye.Quota, bye.Focus, bye.Answer)
	}
	if f.first.Load() != calls+1 {
		t.Fatalf("model calls for another word = %d, want 1", f.first.Load()-calls)
	}
	// Asking about it again: stored in the session, no model call.
	again := ask("bye", "key-s-0003")
	if again.ID != first.ID || again.Answer.Meaning != bye.Answer.Meaning || f.first.Load() != calls+1 {
		t.Fatalf("same word again: %+v calls=%d", again, f.first.Load())
	}
	// The first word still shows its own answer; a word not in the line explains the line.
	if r := ask("now", "key-s-0004"); r.Answer.Meaning != first.Answer.Meaning || r.Focus != "now" {
		t.Fatalf("first word again: %+v", r)
	}
	if r := ask("zebra", "key-s-0005"); r.ID != first.ID || r.Focus != "" || r.Quota.FreeUsed != 1 {
		t.Fatalf("word not in the line: focus=%q %+v", r.Focus, r.Quota)
	}
	// Two follow-ups per line, shared by every word of it, asked in the context of the
	// answer on screen.
	follow := func(key string) (int, explainResp) {
		var r explainResp
		code := e.do("POST", "/v1/explain/"+first.ID+"/followup", alice, map[string]any{"question": "Why?", "idempotency_key": key, "focus": "bye"}, &r)
		return code, r
	}
	if code, r := follow("key-f-0001"); code != 200 || r.FollowupsLeft != 1 || r.Focus != "bye" || r.Answer.Meaning != bye.Answer.Meaning {
		t.Fatalf("follow-up 1: %d left=%d focus=%q", code, r.FollowupsLeft, r.Focus)
	}
	if code, r := follow("key-f-0002"); code != 200 || r.FollowupsLeft != 0 {
		t.Fatalf("follow-up 2: %d %+v", code, r)
	}
	if code, r := follow("key-f-0003"); code != 403 || r.Error.Code != "followup_limit" {
		t.Fatalf("follow-up 3: %d %+v", code, r.Error)
	}
	if r := ask("now", "key-s-0006"); r.FollowupsLeft != 0 || len(r.Followups) != 2 {
		t.Fatalf("follow-ups not shared by the line: %+v", r)
	}
	var q explainQuota
	if e.do("GET", "/v1/explain/quota", alice, nil, &q); q.FreeUsed != 1 {
		t.Fatalf("uses for one line = %d, want 1", q.FreeUsed)
	}
	// Bob asking about "bye" in that line is served from the shared cache.
	calls = f.first.Load()
	b := explainBody("vid00000002", 2, "key-b-0001")
	b["focus"] = "bye"
	if code := e.do("POST", "/v1/explain", "dev:bob", b, nil); code != 200 || f.first.Load() != calls {
		t.Fatalf("bob: %d, model calls %d", code, f.first.Load()-calls)
	}
}

// Concurrent requests about two words of one line, before any session exists: one
// session, one use, both answers kept.
func TestExplainConcurrentWordsOneSession(t *testing.T) {
	e := setup(t)
	f := &explainLLM{delay: 100 * time.Millisecond}
	explainServer(t, e, f)
	var wg sync.WaitGroup
	outs := make([]explainResp, 2)
	for i, focus := range []string{"now", "bye"} {
		wg.Go(func() {
			b := explainBody("vid00000002", 2, fmt.Sprintf("key-c-000%d", i))
			b["focus"] = focus
			e.do("POST", "/v1/explain", "dev:carol", b, &outs[i])
		})
	}
	wg.Wait()
	if outs[0].ID == "" || outs[0].ID != outs[1].ID || outs[0].Focus != "now" || outs[1].Focus != "bye" {
		t.Fatalf("sessions: %+v / %+v", outs[0], outs[1])
	}
	var q explainQuota
	if e.do("GET", "/v1/explain/quota", "dev:carol", nil, &q); q.FreeUsed != 1 {
		t.Fatalf("uses = %d, want 1", q.FreeUsed)
	}
}

// A session keeps at most max word answers; a word already kept stays.
func TestExplainFocusStoreLimit(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	uid, err := e.st.UpsertUser(ctx, store.Identity{FirebaseUID: "focuslimit", Provider: "google.com"})
	must(t, err)
	sess, _, err := e.st.CreateExplainSession(ctx, store.ExplainSession{ID: ids.New(), UserID: uid, IdempotencyKey: "key-l-0001",
		VideoID: "vid00000001", CueID: 1, Lang: "vi", Sentence: "Hello zebra.", Answer: json.RawMessage(`{"meaning":"a"}`), Free: true}, 5)
	must(t, err)
	for _, w := range []string{"hello", "zebra"} {
		if _, err := e.st.AddExplainFocus(ctx, uid, sess.ID, w, json.RawMessage(`{"meaning":"`+w+`"}`), 2); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := e.st.AddExplainFocus(ctx, uid, sess.ID, "third", json.RawMessage(`{}`), 2); !errors.Is(err, store.ErrFocusLimit) {
		t.Fatalf("third word: %v", err)
	}
	got, err := e.st.AddExplainFocus(ctx, uid, sess.ID, "hello", json.RawMessage(`{"meaning":"other"}`), 2)
	if err != nil || string(got.FocusAnswers["hello"]) != `{"meaning": "hello"}` {
		t.Fatalf("kept word: %v %s", err, got.FocusAnswers["hello"])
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
	if code := e.do("GET", "/v1/dictation/today?tz_offset=0&day="+today, alice, nil, &d); code != 200 || d.Used != 0 || d.Limit != 5 || d.Day != today {
		t.Fatalf("today: %d %+v", code, d)
	}
	done := func(key string) (int, day) {
		var r day
		return e.do("POST", "/v1/dictation/done", alice, map[string]any{"day": today, "tz_offset": 0, "key": key, "correct": 8, "total": 10}, &r), r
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
	// Claiming tomorrow's sentences counts on today, which is full.
	tomorrow := time.Now().UTC().AddDate(0, 0, 1).Format(time.DateOnly)
	if code := e.do("POST", "/v1/dictation/done", alice, map[string]any{"day": tomorrow, "tz_offset": 0, "key": "vid00000001:7", "correct": 1, "total": 1}, nil); code != 403 {
		t.Fatalf("tomorrow: %d", code)
	}
	// Another time zone right away does not open another day either.
	if code := e.do("POST", "/v1/dictation/done", alice, map[string]any{"tz_offset": 840, "key": "vid00000001:8", "correct": 1, "total": 1}, nil); code != 403 {
		t.Fatalf("time zone switch: %d", code)
	}
	for name, body := range map[string]map[string]any{
		"bad key":   {"day": today, "tz_offset": 0, "key": "nope", "correct": 1, "total": 1},
		"old day":   {"day": "2020-01-01", "tz_offset": 0, "key": "vid00000001:1", "correct": 1, "total": 1},
		"bad score": {"day": today, "tz_offset": 0, "key": "vid00000001:1", "correct": 5, "total": 1},
		"no tz":     {"day": today, "key": "vid00000001:1", "correct": 1, "total": 1},
		"bad tz":    {"day": today, "tz_offset": 900, "key": "vid00000001:1", "correct": 1, "total": 1},
	} {
		if code := e.do("POST", "/v1/dictation/done", alice, body, nil); code != 400 {
			t.Errorf("%s: %d", name, code)
		}
	}
	if code := e.do("GET", "/v1/dictation/today?day="+today, alice, nil, nil); code != 400 {
		t.Errorf("no tz: %d", code)
	}
	// Premium: unlimited.
	const pam = "dev:pam"
	setPremium(t, e, pam)
	for i := 1; i <= 7; i++ {
		var r day
		if code := e.do("POST", "/v1/dictation/done", pam, map[string]any{"day": today, "tz_offset": 0, "key": fmt.Sprintf("vid00000002:%d", i), "correct": 1, "total": 1}, &r); code != 200 || !r.Premium || r.Limit != 0 {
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
	now := time.Now()
	day := store.LocalDate(now, 420)
	for i := range 3 {
		_, _, err := e.st.RecordDictation(ctx, guest, now, 420, time.Time{}, fmt.Sprintf("vid00000001:%d", i), 1, 1, 5)
		must(t, err)
	}
	_, _, err = e.st.RecordDictation(ctx, acct, now, 420, time.Time{}, "vid00000001:0", 1, 1, 5)
	must(t, err)
	must(t, e.st.MergeUsers(ctx, guest, acct))
	n, err := e.st.DictationUsed(ctx, acct, day)
	must(t, err)
	if n != 3 {
		t.Fatalf("after merge used = %d, want 3", n)
	}
}

// One local day takes new sentences at any moment: the day comes from the learner's
// stored UTC offset, which changes at most every 20 hours; a late (offline) completion
// may still count on yesterday; a day after today counts as today.
func TestDictationDayFromStoredOffset(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	u, err := e.st.UpsertUser(ctx, store.Identity{FirebaseUID: "tz1", Provider: "google.com"})
	must(t, err)
	d := func(s string) time.Time { t, _ := time.Parse(time.DateOnly, s); return t }
	now := time.Date(2026, 12, 18, 20, 0, 0, 0, time.UTC) // 03:00 on the 19th in Hanoi (UTC+7)
	rec := func(at time.Time, off int, reported, key string) (string, int, error) {
		var rd time.Time
		if reported != "" {
			rd = d(reported)
		}
		day, used, err := e.st.RecordDictation(ctx, u, at, off, rd, key, 1, 1, 5)
		return day.Format(time.DateOnly), used, err
	}
	if day, used, err := rec(now, 420, "", "vid00000001:1"); err != nil || day != "2026-12-19" || used != 1 {
		t.Fatalf("first: %s %d %v", day, used, err)
	}
	// An hour later the device says UTC-10 (the 18th there): the stored offset stands.
	if day, _, err := rec(now.Add(time.Hour), -600, "", "vid00000001:2"); err != nil || day != "2026-12-19" {
		t.Fatalf("offset switch adopted at once: %s %v", day, err)
	}
	if day, _, _ := e.st.DictationToday(ctx, u, now.Add(time.Hour), -600); day.Format(time.DateOnly) != "2026-12-19" {
		t.Fatalf("today after a quick offset switch: %s", day)
	}
	// Tomorrow counts as today.
	if day, used, err := rec(now.Add(time.Hour), 840, "2026-12-20", "vid00000001:3"); err != nil || day != "2026-12-19" || used != 3 {
		t.Fatalf("tomorrow: %s %d %v", day, used, err)
	}
	// Yesterday (sent late) counts on yesterday; older days are refused.
	if day, used, err := rec(now.Add(time.Hour), 420, "2026-12-18", "vid00000001:4"); err != nil || day != "2026-12-18" || used != 1 {
		t.Fatalf("yesterday: %s %d %v", day, used, err)
	}
	if _, _, err := rec(now.Add(time.Hour), 420, "2026-12-17", "vid00000001:5"); !errors.Is(err, store.ErrDictationDay) {
		t.Fatalf("two days ago: %v", err)
	}
	// Today fills up at the Free limit whatever day is claimed.
	for i := 6; i <= 7; i++ {
		must(t, func() error {
			_, _, err := rec(now.Add(2*time.Hour), 420, "", fmt.Sprintf("vid00000001:%d", i))
			return err
		}())
	}
	if _, used, err := rec(now.Add(2*time.Hour), 420, "2026-12-20", "vid00000001:8"); !errors.Is(err, store.ErrDictationLimit) || used != 5 {
		t.Fatalf("over the limit via tomorrow: %d %v", used, err)
	}
	// After 20 hours a new offset (travel) is adopted: still the (full) 19th at UTC-10.
	later := now.Add(21 * time.Hour) // 17:00 UTC on the 19th = 07:00 on the 19th at UTC-10
	if day, used, err := rec(later, -600, "", "vid00000002:1"); !errors.Is(err, store.ErrDictationLimit) || day != "2026-12-19" || used != 5 {
		t.Fatalf("travel: %s %d %v", day, used, err)
	}
	// 12 hours later it is the 20th in Hanoi but still the 19th at the adopted UTC-10.
	if day, _, _ := e.st.DictationToday(ctx, u, later.Add(12*time.Hour), 420); day.Format(time.DateOnly) != "2026-12-19" {
		t.Fatalf("today in the new offset: %s", day)
	}
}
