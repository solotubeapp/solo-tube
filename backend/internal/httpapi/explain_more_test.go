package httpapi

import (
	"testing"
)

// AI explain without the service configured answers 503 explain_unavailable.
func TestExplainUnavailable(t *testing.T) {
	e := setup(t)
	var out explainResp
	if code := e.do("POST", "/v1/explain", "dev:alice", explainBody("vid00000001", 1, "key-a-0001"), &out); code != 503 || out.Error.Code != "explain_unavailable" {
		t.Fatalf("explain off: %d %+v", code, out.Error)
	}
	if code := e.do("POST", "/v1/explain/0190a3c4-0000-7000-8000-000000000001/followup", "dev:alice",
		map[string]any{"question": "why", "idempotency_key": "fq-000001"}, &out); code != 503 {
		t.Fatalf("follow-up off: %d", code)
	}
}

// Each table AI explain reads failing gives a 500, never a half-made session.
func TestExplainStoreFailures(t *testing.T) {
	for _, table := range []string{"users", "explain_usage", "explain_sessions", "subtitle_tracks"} {
		t.Run(table, func(t *testing.T) {
			e := setup(t)
			explainServer(t, e, &explainLLM{})
			const alice = "dev:alice"
			e.do("GET", "/v1/me", alice, nil, nil) // the account exists
			e.exec(`ALTER TABLE ` + table + ` RENAME TO ` + table + `_gone`)
			var out explainResp
			if code := e.do("POST", "/v1/explain", alice, explainBody("vid00000001", 1, "key-a-0001"), &out); code != 500 {
				t.Fatalf("explain: %d %+v", code, out.Error)
			}
		})
	}
}

func TestExplainFollowupStoreFailures(t *testing.T) {
	for _, table := range []string{"explain_sessions", "explain_usage", "subtitle_tracks"} {
		t.Run(table, func(t *testing.T) {
			e := setup(t)
			explainServer(t, e, &explainLLM{})
			const alice = "dev:alice"
			var out explainResp
			if code := e.do("POST", "/v1/explain", alice, explainBody("vid00000001", 1, "key-a-0001"), &out); code != 200 {
				t.Fatalf("explain: %d", code)
			}
			e.exec(`ALTER TABLE ` + table + ` RENAME TO ` + table + `_gone`)
			if code := e.do("POST", "/v1/explain/"+out.ID+"/followup", alice, map[string]any{"question": "why", "idempotency_key": "fq-000001"}, nil); code != 500 {
				t.Fatalf("follow-up: %d", code)
			}
		})
	}
}

func TestExplainFollowupEdgeCases(t *testing.T) {
	e := setup(t)
	f := &explainLLM{}
	explainServer(t, e, f)
	const alice = "dev:alice"
	var out explainResp
	if code := e.do("POST", "/v1/explain", alice, explainBody("vid00000001", 1, "key-a-0001"), &out); code != 200 {
		t.Fatalf("explain: %d", code)
	}
	ask := func(body map[string]any) (int, explainResp) {
		var r explainResp
		return e.do("POST", "/v1/explain/"+out.ID+"/followup", alice, body, &r), r
	}
	if code, r := ask(map[string]any{"question": "why", "idempotency_key": "x"}); code != 400 || r.Error.Code != "bad_idempotency_key" {
		t.Fatalf("bad key: %d %+v", code, r.Error)
	}
	// A focus word the session has no answer for falls back to the first answer.
	if code, r := ask(map[string]any{"question": "why", "idempotency_key": "fq-000001", "focus": "elephant"}); code != 200 || len(r.Followups) != 1 {
		t.Fatalf("unknown focus: %d %+v", code, r)
	}
	// The model failing: 503, nothing stored.
	f.fail.Store(true)
	if code, r := ask(map[string]any{"question": "and?", "idempotency_key": "fq-000002"}); code != 503 || r.Error.Code != "explain_unavailable" {
		t.Fatalf("model down: %d %+v", code, r.Error)
	}
	f.fail.Store(false)
	// The line was removed from the subtitles since.
	e.exec(`UPDATE subtitle_tracks SET cues = '[{"i":2,"s":2,"e":4,"t":"Bye now."}]' WHERE video_id = 'vid00000001' AND lang = 'en'`)
	if code, r := ask(map[string]any{"question": "and?", "idempotency_key": "fq-000003"}); code != 404 || r.Error.Code != "not_found" {
		t.Fatalf("line gone: %d %+v", code, r.Error)
	}
	e.exec(`UPDATE subtitle_tracks SET cues = '[{"i":1,"s":0,"e":2,"t":"Hello zebra."},{"i":2,"s":2,"e":4,"t":"Bye now."}]' WHERE video_id = 'vid00000001' AND lang = 'en'`)
	// A stored answer that no longer decodes is a server error, on follow-up and on reopen.
	if code := e.do("POST", "/v1/explain", alice, explainBody("vid00000001", 2, "key-a-0002"), nil); code != 200 {
		t.Fatalf("other line: %d", code)
	}
	e.exec(`UPDATE explain_sessions SET answer = '"not an object"'`)
	if code, _ := ask(map[string]any{"question": "and?", "idempotency_key": "fq-000004"}); code != 500 {
		t.Fatalf("broken answer on follow-up: %d", code)
	}
	if code := e.do("POST", "/v1/explain", alice, explainBody("vid00000001", 2, "key-a-0002"), nil); code != 500 {
		t.Fatalf("broken answer on reopen: %d", code)
	}
	e.exec(`UPDATE explain_sessions SET answer = '{}', followups = '[{"key":"k","q":"q","answer":"not an object","at":"2026-01-01T00:00:00Z"}]'`)
	if code := e.do("POST", "/v1/explain", alice, explainBody("vid00000001", 2, "key-a-0002"), nil); code != 500 {
		t.Fatalf("broken follow-up on reopen: %d", code)
	}
}

// Asking about another word of a line already explained adds it to the session; the
// store refusing that is a 500.
func TestExplainFocusStoreFailure(t *testing.T) {
	e := setup(t)
	explainServer(t, e, &explainLLM{})
	const alice = "dev:alice"
	body := explainBody("vid00000001", 1, "key-a-0001")
	if code := e.do("POST", "/v1/explain", alice, body, nil); code != 200 {
		t.Fatalf("explain: %d", code)
	}
	e.exec(`ALTER TABLE explain_sessions ADD CONSTRAINT no_focus CHECK (focus_answers = '{}') NOT VALID`)
	body = explainBody("vid00000001", 1, "key-a-0002")
	body["focus"] = "zebra"
	if code := e.do("POST", "/v1/explain", alice, body, nil); code != 500 {
		t.Fatalf("focus store failure: %d", code)
	}
}
