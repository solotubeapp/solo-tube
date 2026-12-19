package httpapi

import (
	"context"
	"testing"
	"time"
)

func TestFeedAndRelatedStoreFailures(t *testing.T) {
	e := setup(t)
	const tok = "dev:feedfail"
	e.userID(tok)
	e.exec(`ALTER TABLE follows RENAME TO follows_gone`)
	if code, _, b := e.raw("GET", "/v1/feed/following", tok, "", nil); code != 500 || errCode(b) != "internal" {
		t.Fatalf("following: %d %s", code, b)
	}
	e.exec(`ALTER TABLE follows_gone RENAME TO follows`)
	restore := e.failQuery("videos", "%WITH src AS (SELECT embedding, channel_id FROM videos%")
	if code, _, b := e.raw("GET", "/v1/videos/vid00000001/related", tok, "", nil); code != 500 || errCode(b) != "internal" {
		t.Fatalf("related: %d %s", code, b)
	}
	restore()
}

// A finished video whose interest update fails is still saved (the update is logged).
func TestProgressInterestFailure(t *testing.T) {
	e := setup(t)
	const tok = "dev:interest"
	e.userID(tok)
	e.exec(`UPDATE videos SET embedding = array_fill(0.1, ARRAY[768])::vector WHERE id = 'vid00000001'`)
	defer e.failQuery("users", "%SELECT interest FROM users%")()
	if code := e.do("PUT", "/v1/videos/vid00000001/progress", tok, map[string]any{"position_sec": 290, "duration_sec": 300}, nil); code != 204 {
		t.Fatalf("progress: %d", code)
	}
	var done bool
	must(t, e.st.Pool.QueryRow(context.Background(), `SELECT completed FROM watch_progress`).Scan(&done))
	if !done {
		t.Fatal("progress not saved")
	}
}

func TestDictionaryLookupLimits(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	const tok = "dev:lookuplim"
	uid := e.userID(tok)
	// The learner's daily generation budget is spent: a new word is refused.
	day := time.Now().UTC().Format("20060102")
	must(t, e.rdb.Set(ctx, "dgen:u:"+day+":"+uid.String(), 1000, time.Hour).Err())
	if code, _, b := e.raw("GET", "/v1/dictionary/brandnew?lang=vi", tok, "", nil); code != 429 || errCode(b) != "lookup_limit" {
		t.Fatalf("budget: %d %s", code, b)
	}
	// Pronunciation lookups fail open when the plan or the counter cannot be read.
	e.fillDictionary(1)
	restore := e.failQuery("user_devices", "%SELECT u.premium_until, d.premium_at%")
	if code, _, _ := e.lookup(tok, "wordaa", "audio"); code != 200 {
		t.Fatalf("audio, plan unreadable: %d", code)
	}
	restore()
	e.rdb.AddHook(failRedis("evalsha", "lk:a:"))
	if code, _, _ := e.lookup(tok, "wordaa", "audio"); code != 200 {
		t.Fatalf("audio, counter down: %d", code)
	}
}

func TestDictationRequests(t *testing.T) {
	e := setup(t)
	const tok = "dev:dictreq"
	e.userID(tok)
	for _, c := range []struct {
		method, path, body string
		code               string
	}{
		{"POST", "/v1/dictation/done", `{"tz_offset":`, "bad_request"},
		{"POST", "/v1/dictation/done", `{"tz_offset":9999,"key":"vid00000001:1","correct":1,"total":1}`, "bad_tz"},
		{"POST", "/v1/dictation/done", `{"tz_offset":420,"day":"19/12/2026","key":"vid00000001:1","correct":1,"total":1}`, "bad_day"},
	} {
		if code, _, b := e.raw(c.method, c.path, tok, c.body, nil); code != 400 || errCode(b) != c.code {
			t.Errorf("%s: %d %s", c.body, code, b)
		}
	}
	restore := e.failQuery("user_devices", "%SELECT u.premium_until, d.premium_at%")
	if code, _, b := e.raw("POST", "/v1/dictation/done", tok, `{"tz_offset":420,"key":"vid00000001:1","correct":1,"total":1}`, nil); code != 500 || errCode(b) != "internal" {
		t.Fatalf("plan unreadable: %d %s", code, b)
	}
	restore()
	e.exec(`ALTER TABLE dictation_log RENAME TO dictation_log_gone`)
	if code, _, b := e.raw("POST", "/v1/dictation/done", tok, `{"tz_offset":420,"key":"vid00000001:1","correct":1,"total":1}`, nil); code != 500 || errCode(b) != "internal" {
		t.Fatalf("record: %d %s", code, b)
	}
	e.exec(`ALTER TABLE dictation_log_gone RENAME TO dictation_log`)
	e.exec(`ALTER TABLE dictation_tz RENAME TO dictation_tz_gone`)
	if code, _, b := e.raw("GET", "/v1/dictation/today?tz_offset=420", tok, "", nil); code != 500 || errCode(b) != "internal" {
		t.Fatalf("today: %d %s", code, b)
	}
}
