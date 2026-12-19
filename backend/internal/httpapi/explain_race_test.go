package httpapi

import (
	"context"
	"net/http"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/llm"
)

// hookLLM runs before() once, on the first call whose prompt matches, while the
// handler waits for the model: the place where a concurrent request or a failing
// store can step in between the handler's checks and its writes.
type hookLLM struct {
	explainLLM
	match  string
	before func(ctx context.Context) error
	fired  atomic.Bool
}

func (h *hookLLM) Generate(ctx context.Context, r llm.Request) (llm.Response, error) {
	if h.before != nil && strings.Contains(r.Prompt, h.match) && h.fired.CompareAndSwap(false, true) {
		if err := h.before(ctx); err != nil {
			return llm.Response{}, err
		}
	}
	return h.explainLLM.Generate(ctx, r)
}

const followupPrompt = "The learner's question:"

func withFocus(b map[string]any, focus string) map[string]any {
	b["focus"] = focus
	return b
}

// Past the words-per-session cap another word shows the first answer, without a model call.
func TestExplainFocusWordCap(t *testing.T) {
	e := setup(t)
	f := &explainLLM{}
	explainServer(t, e, f)
	const alice = "dev:alice"
	var first explainResp
	if code := e.do("POST", "/v1/explain", alice, withFocus(explainBody("vid00000001", 1, "key-c-0001"), "zebra"), &first); code != 200 {
		t.Fatalf("explain: %d", code)
	}
	e.exec(`UPDATE explain_sessions SET focus_answers = (SELECT jsonb_object_agg('w' || g, answer) FROM generate_series(1, $1) g)`, ExplainMaxFocusWords)
	calls := f.first.Load()
	var out explainResp
	if code := e.do("POST", "/v1/explain", alice, withFocus(explainBody("vid00000001", 1, "key-c-0002"), "hello"), &out); code != 200 ||
		out.Focus != "zebra" || out.ID != first.ID || f.first.Load() != calls {
		t.Fatalf("capped: %d focus %q calls %d->%d", code, out.Focus, calls, f.first.Load())
	}
}

func TestExplainPremiumDailyCountFailure(t *testing.T) {
	e := setup(t)
	explainServer(t, e, &explainLLM{})
	const alice = "dev:alice"
	setPremium(t, e, alice)
	restore := e.failQuery("explain_sessions", "%count(*) FROM explain_sessions%")
	defer restore()
	if code, _, b := e.raw("POST", "/v1/explain", alice, `{"video_id":"vid00000001","cue":1,"idempotency_key":"key-d-0001"}`, nil); code != 500 || errCode(b) != "internal" {
		t.Fatalf("daily count: %d %s", code, b)
	}
}

// The last Free use is taken by another request while this one waits for the model.
func TestExplainFreeUseTakenConcurrently(t *testing.T) {
	e := setup(t)
	h := &hookLLM{}
	explainServer(t, e, h)
	const alice = "dev:alice"
	for i := range ExplainFreeUses - 1 {
		e.exec(`UPDATE subtitle_tracks SET cues = cues || jsonb_build_array(jsonb_build_object('i', $1::int, 's', $1::int * 2, 'e', $1::int * 2 + 2, 't', 'Line number ' || $1::int || ' here.'))
			WHERE video_id = 'vid00000002' AND lang = 'en'`, 10+i)
		if code := e.do("POST", "/v1/explain", alice, explainBody("vid00000002", 10+i, "key-u-000"+string(rune('a'+i))), nil); code != 200 {
			t.Fatalf("use %d: %d", i, code)
		}
	}
	h.match = "Hello zebra"
	h.before = func(context.Context) error {
		if code := e.do("POST", "/v1/explain", alice, explainBody("vid00000001", 2, "key-u-inner"), nil); code != 200 {
			t.Errorf("inner: %d", code)
		}
		return nil
	}
	var out explainResp
	if code := e.do("POST", "/v1/explain", alice, explainBody("vid00000001", 1, "key-u-outer"), &out); code != 403 || out.Error.Code != "explain_limit" {
		t.Fatalf("outer: %d %+v", code, out.Error)
	}
}

func TestExplainCreateSessionFailure(t *testing.T) {
	e := setup(t)
	h := &hookLLM{match: "Hello zebra"}
	explainServer(t, e, h)
	h.before = func(context.Context) error {
		e.exec(`ALTER TABLE explain_sessions ADD CONSTRAINT no_new CHECK (false) NOT VALID`)
		return nil
	}
	if code, _, b := e.raw("POST", "/v1/explain", "dev:alice", `{"video_id":"vid00000001","cue":1,"idempotency_key":"key-f-0001"}`, nil); code != 500 || errCode(b) != "internal" {
		t.Fatalf("create: %d %s", code, b)
	}
}

// Two requests open the same line about different words at once: the second keeps
// its answer in the first one's session and shows the quota after the first one's use
// (regression: it showed the quota from before), or answers 500 when the store fails.
func TestExplainSameLineConcurrently(t *testing.T) {
	for _, broken := range []string{"", "focus", "quota"} {
		t.Run("broken="+broken, func(t *testing.T) {
			e := setup(t)
			h := &hookLLM{match: `tapped the word "zebra"`}
			explainServer(t, e, h)
			const alice = "dev:alice"
			var inner explainResp
			h.before = func(context.Context) error {
				if code := e.do("POST", "/v1/explain", alice, withFocus(explainBody("vid00000001", 1, "key-s-inner"), "hello"), &inner); code != 200 {
					t.Errorf("inner: %d", code)
				}
				switch broken {
				case "focus":
					e.exec(`ALTER TABLE explain_sessions ADD CONSTRAINT no_focus CHECK (focus_answers = '{}') NOT VALID`)
				case "quota":
					e.exec(`ALTER TABLE explain_usage RENAME TO explain_usage_gone`)
				}
				return nil
			}
			var out explainResp
			code := e.do("POST", "/v1/explain", alice, withFocus(explainBody("vid00000001", 1, "key-s-outer"), "zebra"), &out)
			if broken != "" {
				if code != 500 {
					t.Fatalf("store fails: %d", code)
				}
				return
			}
			if code != 200 || out.ID != inner.ID || out.Focus != "zebra" || out.Quota.FreeUsed != 1 {
				t.Fatalf("merged: %d %+v (inner %s)", code, out, inner.ID)
			}
		})
	}
}

// Another word of an opened line while the model is down: 503, the session unchanged.
func TestExplainNewFocusModelDown(t *testing.T) {
	e := setup(t)
	f := &explainLLM{}
	explainServer(t, e, f)
	const alice = "dev:alice"
	if code := e.do("POST", "/v1/explain", alice, withFocus(explainBody("vid00000001", 1, "key-m-0001"), "zebra"), nil); code != 200 {
		t.Fatalf("explain: %d", code)
	}
	f.fail.Store(true)
	var out explainResp
	if code := e.do("POST", "/v1/explain", alice, withFocus(explainBody("vid00000001", 1, "key-m-0002"), "hello"), &out); code != 503 || out.Error.Code != "explain_unavailable" {
		t.Fatalf("model down: %d %+v", code, out.Error)
	}
}

func TestExplainFollowupRaces(t *testing.T) {
	e := setup(t)
	h := &hookLLM{}
	explainServer(t, e, h)
	const alice = "dev:alice"
	var s explainResp
	if code := e.do("POST", "/v1/explain", alice, explainBody("vid00000001", 1, "key-r-0001"), &s); code != 200 {
		t.Fatalf("explain: %d", code)
	}
	path := "/v1/explain/" + s.ID + "/followup"
	if code, _, b := e.raw("POST", path, alice, `{"question":`, nil); code != 400 || errCode(b) != "bad_request" {
		t.Fatalf("malformed: %d %s", code, b)
	}
	ask := func(key string) (int, string) {
		var r explainResp
		code := e.do("POST", path, alice, map[string]any{"question": "Why?", "idempotency_key": key}, &r)
		return code, r.Error.Code
	}

	// The learner leaves while the model answers: nothing is written, nothing stored.
	h.match = followupPrompt
	h.before = func(ctx context.Context) error { <-ctx.Done(); return ctx.Err() }
	ctx, cancel := context.WithTimeout(context.Background(), 300*time.Millisecond)
	req, _ := http.NewRequestWithContext(ctx, "POST", e.srv.URL+path, strings.NewReader(`{"question":"Why?","idempotency_key":"fq-cancel1"}`))
	req.Header.Set("Authorization", "Bearer "+alice)
	req.Header.Set("Content-Type", "application/json")
	if _, err := http.DefaultClient.Do(req); err == nil {
		t.Fatal("cancelled request answered")
	}
	cancel()
	time.Sleep(100 * time.Millisecond)
	var n int
	must(t, e.st.Pool.QueryRow(context.Background(), `SELECT jsonb_array_length(followups) FROM explain_sessions`).Scan(&n))
	if n != 0 {
		t.Fatalf("cancelled follow-up stored: %d", n)
	}

	// One follow-up used; the second (the last Free one) is taken by a concurrent
	// request while this one waits for the model.
	if code, _ := ask("fq-r-00001"); code != 200 {
		t.Fatalf("first follow-up: %d", code)
	}
	h.fired.Store(false)
	h.before = func(context.Context) error {
		if code, _ := ask("fq-r-inner"); code != 200 {
			t.Errorf("inner: %d", code)
		}
		return nil
	}
	if code, c := ask("fq-r-outer"); code != 403 || c != "followup_limit" {
		t.Fatalf("raced limit: %d %s", code, c)
	}
}

func TestExplainFollowupStoreFailsAfterModel(t *testing.T) {
	e := setup(t)
	h := &hookLLM{match: followupPrompt}
	explainServer(t, e, h)
	const alice = "dev:alice"
	var s explainResp
	if code := e.do("POST", "/v1/explain", alice, explainBody("vid00000001", 1, "key-x-0001"), &s); code != 200 {
		t.Fatalf("explain: %d", code)
	}
	h.before = func(context.Context) error {
		e.exec(`ALTER TABLE explain_sessions ADD CONSTRAINT no_followups CHECK (jsonb_array_length(followups) = 0) NOT VALID`)
		return nil
	}
	if code, _, b := e.raw("POST", "/v1/explain/"+s.ID+"/followup", alice, `{"question":"Why?","idempotency_key":"fq-x-00001"}`, nil); code != 500 || errCode(b) != "internal" {
		t.Fatalf("append: %d %s", code, b)
	}
}
