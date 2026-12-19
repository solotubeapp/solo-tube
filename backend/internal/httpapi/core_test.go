package httpapi

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/hibiken/asynq"

	"github.com/solotubeapp/solo-tube/backend/internal/auth"
	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/pipeline"
	"github.com/solotubeapp/solo-tube/backend/internal/segment"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/stt"
)

// raw sends a request with a literal body and extra headers, and returns the status,
// the response headers and the body.
func (e *env) raw(method, path, token, body string, headers map[string]string) (int, http.Header, []byte) {
	e.t.Helper()
	req, _ := http.NewRequest(method, e.srv.URL+path, strings.NewReader(body))
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("X-Device-Id", testDevice)
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		e.t.Fatal(err)
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(resp.Body)
	return resp.StatusCode, resp.Header, b
}

// errCode is the error code of a JSON error answer.
func errCode(b []byte) string {
	var e apiError
	_ = json.Unmarshal(b, &e)
	return e.Error.Code
}

func (e *env) exec(sql string, args ...any) {
	e.t.Helper()
	_, err := e.st.Pool.Exec(context.Background(), sql, args...)
	must(e.t, err)
}

// failQuery makes only the statements whose text matches the SQL LIKE pattern fail
// when they read table, so a test can break one of several queries on the same table.
func (e *env) failQuery(table, like string) (restore func()) {
	e.t.Helper()
	return e.failQueryAfter(table, like, 0)
}

// failQueryAfter is failQuery letting the first skip matching statements through (two
// runs of one statement differ only in their parameters). The table is swapped for an
// updatable view over it whose check is a one-time filter: evaluated once per use of
// the table in a statement, also when the read finds no rows. Statements are counted
// once each (by their start time), however often they use the table. The returned
// func restores the table.
func (e *env) failQueryAfter(table, like string, skip int) (restore func()) {
	e.t.Helper()
	e.exec(`CREATE TABLE IF NOT EXISTS test_fail_state (stmt timestamptz, n int)`)
	e.exec(`DELETE FROM test_fail_state`)
	e.exec(`INSERT INTO test_fail_state VALUES (NULL, 0)`)
	// Counting writes, which a STABLE function may not do itself.
	e.exec(`CREATE OR REPLACE FUNCTION test_fail_count() RETURNS int LANGUAGE plpgsql VOLATILE AS $$
		DECLARE cnt int;
		BEGIN
			UPDATE test_fail_state s SET n = s.n + 1, stmt = statement_timestamp() WHERE s.stmt IS DISTINCT FROM statement_timestamp();
			SELECT s.n INTO cnt FROM test_fail_state s;
			RETURN cnt;
		END $$`)
	e.exec(`CREATE OR REPLACE FUNCTION test_fail_query(pat text, skip int) RETURNS boolean LANGUAGE plpgsql STABLE AS $$
		BEGIN
			IF current_query() ILIKE pat AND test_fail_count() > skip THEN RAISE EXCEPTION 'injected failure'; END IF;
			RETURN true;
		END $$`)
	e.exec(`ALTER TABLE ` + table + ` RENAME TO ` + table + `_real`)
	e.exec(fmt.Sprintf(`CREATE VIEW %s AS SELECT * FROM %s_real WHERE test_fail_query(%s, %d)`, table, table, quoteLiteral(like), skip))
	return func() {
		e.exec(`DROP VIEW ` + table)
		e.exec(`ALTER TABLE ` + table + `_real RENAME TO ` + table)
	}
}

// failRows makes every read of table fail when it reaches a row matching the SQL
// condition (e.g. "lang = 'vi'"), so a test can break one of two reads that share a
// statement and differ only in their parameters. The returned func restores it.
func (e *env) failRows(table, cond string) (restore func()) {
	e.t.Helper()
	e.exec(`CREATE OR REPLACE FUNCTION test_fail_row() RETURNS boolean LANGUAGE plpgsql AS $$
		BEGIN RAISE EXCEPTION 'injected failure'; END $$`)
	e.exec(`ALTER TABLE ` + table + ` RENAME TO ` + table + `_real`)
	e.exec(`CREATE VIEW ` + table + ` AS SELECT * FROM ` + table + `_real WHERE CASE WHEN ` + cond + ` THEN test_fail_row() ELSE true END`)
	return func() {
		e.exec(`DROP VIEW ` + table)
		e.exec(`ALTER TABLE ` + table + `_real RENAME TO ` + table)
	}
}

// failWrites makes every write of the given kinds ("INSERT OR UPDATE", "DELETE", ...)
// to table fail; reads still work. The returned func removes the trigger.
func (e *env) failWrites(table, kinds string) (restore func()) {
	e.t.Helper()
	e.exec(`CREATE OR REPLACE FUNCTION test_fail_write() RETURNS trigger LANGUAGE plpgsql AS $$
		BEGIN RAISE EXCEPTION 'injected failure'; END $$`)
	e.exec(`CREATE TRIGGER test_fail_write BEFORE ` + kinds + ` ON ` + table + ` FOR EACH ROW EXECUTE FUNCTION test_fail_write()`)
	return func() { e.exec(`DROP TRIGGER test_fail_write ON ` + table) }
}

func quoteLiteral(s string) string { return "'" + strings.ReplaceAll(s, "'", "''") + "'" }

// Every JSON endpoint refuses malformed bodies and unknown fields with 400 bad_request.
func TestMalformedBodies(t *testing.T) {
	e := setup(t)
	const tok = "dev:malformed"
	for _, c := range []struct{ method, path string }{
		{"PATCH", "/v1/me"}, {"POST", "/v1/me/merge"}, {"PUT", "/v1/videos/vid00000001/progress"},
		{"POST", "/v1/videos/vid00000001/feedback"}, {"POST", "/v1/events"}, {"PATCH", "/v1/me/settings"},
		{"POST", "/v1/auth/email/start"}, {"POST", "/v1/auth/email/verify"},
	} {
		e.withOTP()
		code, _, b := e.raw(c.method, c.path, tok, `{"nope":`, nil)
		if code != 400 || errCode(b) != "bad_request" {
			t.Errorf("%s %s: %d %s", c.method, c.path, code, b)
		}
	}
	for _, path := range []string{"/internal/edge/lease", "/internal/edge/jobs/vid00000001/fail", "/internal/edge/jobs/vid00000001/transcript"} {
		code, _, b := e.raw("POST", path, "edge-secret", `{"nope":`, nil)
		if code != 400 {
			t.Errorf("%s: %d %s", path, code, b)
		}
	}
}

func TestProfileValidationAndSettings(t *testing.T) {
	e := setup(t)
	const tok = "dev:profile"
	for body, want := range map[string]string{
		`{"level": 11}`: "bad_level",
		`{"level": 0}`:  "bad_level",
		`{"display_name": "` + strings.Repeat("x", 61) + `"}`: "bad_name",
	} {
		code, _, b := e.raw("PATCH", "/v1/me", tok, body, nil)
		if code != 400 || errCode(b) != want {
			t.Errorf("%s: %d %s", body, code, b)
		}
	}
	var settings map[string]any
	if code := e.do("GET", "/v1/me/settings", tok, nil, &settings); code != 200 {
		t.Fatalf("settings: %d", code)
	}
	if code := e.do("PATCH", "/v1/me/settings", tok, map[string]any{"rate": 1.25}, &settings); code != 200 || settings["rate"] != 1.25 {
		t.Fatalf("patch settings: %d %v", code, settings)
	}
	if code := e.do("GET", "/v1/me/settings", tok, nil, &settings); code != 200 || settings["rate"] != 1.25 {
		t.Fatalf("settings after patch: %d %v", code, settings)
	}
	// The entitlement lookup failing makes GET /me fail as a whole.
	e.exec(`ALTER TABLE user_devices RENAME TO user_devices_gone`)
	if code := e.do("GET", "/v1/me", tok, nil, nil); code != 500 {
		t.Fatalf("me without devices table: %d", code)
	}
}

func TestMergeGuestRules(t *testing.T) {
	e := setup(t)
	// A guest cannot merge into itself, a signed-in token is not a guest token.
	if code, _, b := e.raw("POST", "/v1/me/merge", "dev:anon-a", `{"guest_token":"dev:anon-b"}`, nil); code != 400 || errCode(b) != "not_signed_in" {
		t.Fatalf("guest merging: %d %s", code, b)
	}
	if code, _, b := e.raw("POST", "/v1/me/merge", "dev:signed", `{"guest_token":"dev:other"}`, nil); code != 400 || errCode(b) != "bad_guest_token" {
		t.Fatalf("non-guest token: %d %s", code, b)
	}
	if code, _, b := e.raw("POST", "/v1/me/merge", "dev:signed", `{"guest_token":"garbage"}`, nil); code != 400 || errCode(b) != "bad_guest_token" {
		t.Fatalf("garbage token: %d %s", code, b)
	}
	// A guest that never made a request has nothing to merge.
	if code := e.do("POST", "/v1/me/merge", "dev:signed", map[string]any{"guest_token": "dev:anon-never"}, nil); code != 204 {
		t.Fatalf("unknown guest: %d", code)
	}
	// The merge itself failing is a 500.
	e.do("GET", "/v1/me", "dev:anon-real", nil, nil)
	e.exec(`ALTER TABLE watch_progress RENAME TO watch_progress_gone`)
	if code := e.do("POST", "/v1/me/merge", "dev:signed", map[string]any{"guest_token": "dev:anon-real"}, nil); code != 500 {
		t.Fatalf("failing merge: %d", code)
	}
}

func TestVideoDetailRelatedAndTrending(t *testing.T) {
	e := setup(t)
	const tok = "dev:viewer"
	var d map[string]any
	if code := e.do("GET", "/v1/videos/vid00000001", tok, nil, &d); code != 200 || d["id"] != "vid00000001" {
		t.Fatalf("detail: %d %v", code, d)
	}
	if code := e.do("GET", "/v1/videos/zzzzzzzzzzz", tok, nil, nil); code != 404 {
		t.Fatalf("missing video: %d", code)
	}
	if code := e.do("GET", "/v1/videos/bad!", tok, nil, nil); code != 400 {
		t.Fatalf("bad id: %d", code)
	}
	var rel struct {
		Items []map[string]any `json:"items"`
	}
	if code := e.do("GET", "/v1/videos/vid00000001/related", tok, nil, &rel); code != 200 {
		t.Fatalf("related: %d", code)
	}
	for _, it := range rel.Items {
		if it["id"] == "vid00000001" {
			t.Fatal("a video is related to itself")
		}
	}
	if code := e.do("GET", "/v1/videos/bad!/related", tok, nil, nil); code != 400 {
		t.Fatalf("related bad id: %d", code)
	}
	testRecomputeTrending(t, e)
	var page struct {
		Items []map[string]any `json:"items"`
	}
	if code := e.do("GET", "/v1/feed/trending", tok, nil, &page); code != 200 {
		t.Fatalf("trending: %d", code)
	}
	if code, _, b := e.raw("GET", "/v1/feed/for_you?cursor=nope", tok, "", nil); code != 400 || errCode(b) != "bad_cursor" {
		t.Fatalf("bad cursor: %d %s", code, b)
	}
	// Related: ids found but the cards fail.
	e.exec(`ALTER TABLE channels RENAME TO channels_gone`)
	if code := e.do("GET", "/v1/videos/vid00000001/related", tok, nil, nil); code != 500 {
		t.Fatalf("related cards failing: %d", code)
	}
}

func testRecomputeTrending(t *testing.T, e *env) {
	t.Helper()
	must(t, e.st.RecomputeTrending(context.Background()))
}

func TestProgressFeedbackAndFollow(t *testing.T) {
	e := setup(t)
	const tok = "dev:progress"
	for body, want := range map[string]int{
		`{"position_sec": -1}`:                                             400,
		`{"position_sec": 30000}`:                                          400,
		`{"position_sec": 10, "watched_delta_sec": 700}`:                   400,
		`{"position_sec": 10, "watched_delta_sec": 5, "tz_offset": 99999}`: 400,
	} {
		if code, _, b := e.raw("PUT", "/v1/videos/vid00000001/progress", tok, body, nil); code != want {
			t.Errorf("%s: %d %s", body, code, b)
		}
	}
	if code := e.do("PUT", "/v1/videos/bad!/progress", tok, map[string]any{}, nil); code != 400 {
		t.Fatalf("bad video id: %d", code)
	}
	if code := e.do("PUT", "/v1/videos/zzzzzzzzzzz/progress", tok, map[string]any{"position_sec": 1}, nil); code != 404 {
		t.Fatalf("unknown video: %d", code)
	}
	// Watch time and interest updates failing only log: progress is still saved.
	e.exec(`ALTER TABLE watch_days RENAME TO watch_days_gone`)
	if code := e.do("PUT", "/v1/videos/vid00000001/progress", tok, map[string]any{"position_sec": 290, "watched_delta_sec": 30, "duration_sec": 300, "completed": true, "tz_offset": 420}, nil); code != 204 {
		t.Fatalf("progress with watch time failing: %d", code)
	}
	e.exec(`ALTER TABLE watch_days_gone RENAME TO watch_days`)

	// Feedback: types, unknown video, level adjustments.
	var me map[string]any
	e.do("GET", "/v1/me", tok, nil, &me)
	level := me["level"].(float64)
	if code := e.do("POST", "/v1/videos/vid00000001/feedback", tok, map[string]any{"type": "too_easy"}, nil); code != 204 {
		t.Fatalf("too easy: %d", code)
	}
	e.do("GET", "/v1/me", tok, nil, &me)
	if me["level"].(float64) != level+0.25 {
		t.Fatalf("level %v after too_easy, was %v", me["level"], level)
	}
	if code := e.do("POST", "/v1/videos/vid00000001/feedback", tok, map[string]any{"type": "too_hard"}, nil); code != 204 {
		t.Fatalf("too hard: %d", code)
	}
	e.do("GET", "/v1/me", tok, nil, &me)
	if me["level"].(float64) != level {
		t.Fatalf("level %v after too_hard", me["level"])
	}
	if code, _, b := e.raw("POST", "/v1/videos/vid00000001/feedback", tok, `{"type":"meh"}`, nil); code != 400 || errCode(b) != "bad_type" {
		t.Fatalf("bad type: %d %s", code, b)
	}
	if code := e.do("POST", "/v1/videos/zzzzzzzzzzz/feedback", tok, map[string]any{"type": "not_interested"}, nil); code != 404 {
		t.Fatalf("unknown video feedback: %d", code)
	}
	if code := e.do("POST", "/v1/videos/bad!/feedback", tok, map[string]any{"type": "not_interested"}, nil); code != 400 {
		t.Fatalf("bad id feedback: %d", code)
	}
	// Adjusting the level fails after the feedback is stored.
	e.exec(`ALTER TABLE users ADD CONSTRAINT frozen_level CHECK (level = 5) NOT VALID`)
	for _, typ := range []string{"too_hard", "too_easy"} {
		if code := e.do("POST", "/v1/videos/vid00000002/feedback", tok, map[string]any{"type": typ}, nil); code != 500 {
			t.Errorf("%s with level frozen: %d", typ, code)
		}
	}

	// Follow / unfollow.
	for _, m := range []string{"PUT", "DELETE"} {
		if code := e.do(m, "/v1/channels/nope/follow", tok, nil, nil); code != 400 {
			t.Errorf("%s bad channel: %d", m, code)
		}
	}
	if code := e.do("PUT", "/v1/channels/UCzzzzzzzzzzzzzzzzzzzzzz/follow", tok, nil, nil); code != 404 {
		t.Fatalf("follow unknown: %d", code)
	}
	if code := e.do("PUT", "/v1/channels/UCtest00000000000000000a/follow", tok, nil, nil); code != 204 {
		t.Fatalf("follow: %d", code)
	}
	if code := e.do("DELETE", "/v1/channels/UCtest00000000000000000a/follow", tok, nil, nil); code != 204 {
		t.Fatalf("unfollow: %d", code)
	}
	var page struct {
		Items []any `json:"items"`
	}
	if e.do("GET", "/v1/feed/following", tok, nil, &page); len(page.Items) != 0 {
		t.Fatalf("following feed after unfollow: %d items", len(page.Items))
	}
}

func TestDictionaryLookupModes(t *testing.T) {
	e := setup(t)
	const tok = "dev:dict"
	if code, _, b := e.raw("GET", "/v1/dictionary/zebra?lang=fr", tok, "", nil); code != 400 || errCode(b) != "bad_lang" {
		t.Fatalf("bad lang: %d %s", code, b)
	}
	if code, _, b := e.raw("GET", "/v1/dictionary/zebra?src=xx", tok, "", nil); code != 400 || errCode(b) != "bad_src" {
		t.Fatalf("bad src: %d %s", code, b)
	}
	if code, _, _ := e.raw("GET", "/v1/dictionary/zebra?tz_offset=abc", tok, "", nil); code != 400 {
		t.Fatalf("bad tz: %d", code)
	}
	var entry map[string]any
	if code := e.do("GET", "/v1/dictionary/zebra?src=audio&lang=vi", tok, nil, &entry); code != 200 || entry["meaning"] != nil && entry["meaning"] != "" {
		t.Fatalf("audio lookup has a translation: %d %v", code, entry)
	}
	// The audio lookups of a Free learner are capped per day. The day is the one the
	// server counts in: the first lookup above pinned the learner's offset, so near
	// midnight UTC it can differ from the UTC date.
	uid := e.userID(tok)
	day := e.api.translateDay(context.Background(), uid, 0, time.Now())
	for i := 0; i < audioLookupsPerDay; i++ {
		e.rdb.Incr(context.Background(), "lk:a:"+uid.String()+":"+day.Format(time.DateOnly))
	}
	if code, _, b := e.raw("GET", "/v1/dictionary/zebra?src=audio&lang=vi&tz_offset=0", tok, "", nil); code != 429 || errCode(b) != "lookup_limit" {
		t.Fatalf("audio cap: %d %s", code, b)
	}
	// A word the model does not know: 404; the dictionary down: 503.
	e.api.Dict.LLM = failingLLM{}
	if code, _, b := e.raw("GET", "/v1/dictionary/quokka", tok, "", nil); code != 503 || errCode(b) != "dictionary_unavailable" {
		t.Fatalf("dictionary down: %d %s", code, b)
	}
}

type failingLLM struct{ noLLM }

func (failingLLM) Generate(context.Context, llm.Request) (llm.Response, error) {
	return llm.Response{}, errors.New("model down")
}

func TestEventsValidation(t *testing.T) {
	e := setup(t)
	const tok = "dev:events"
	many := make([]map[string]any, maxEventsPerBatch+1)
	for i := range many {
		many[i] = map[string]any{"event_id": "01a2895a-a1de-73b9-89f0-8cfd6fef56a5", "type": "video_start"}
	}
	if code := e.do("POST", "/v1/events", tok, map[string]any{"events": many}, nil); code != 413 {
		t.Fatalf("too many: %d", code)
	}
	long := strings.Repeat("s", 40)
	bad := "bad!"
	future := time.Now().Add(72 * time.Hour)
	var acc map[string]int
	code := e.do("POST", "/v1/events", tok, map[string]any{"events": []map[string]any{
		{"event_id": "00000000-0000-0000-0000-000000000000", "type": "video_start"},
		{"event_id": "01a2895a-a1de-73b9-89f0-8cfd6fef5601", "type": "BAD TYPE"},
		{"event_id": "01a2895a-a1de-73b9-89f0-8cfd6fef5602", "type": "video_start", "video_id": bad},
		{"event_id": "01a2895a-a1de-73b9-89f0-8cfd6fef5603", "type": "video_start", "channel_id": bad},
		{"event_id": "01a2895a-a1de-73b9-89f0-8cfd6fef5604", "type": "video_start", "surface": long},
	}}, &acc)
	if code != 200 || acc["accepted"] != 0 || acc["rejected"] != 5 {
		t.Fatalf("all rejected: %d %v", code, acc)
	}
	// A clock far off keeps the event without its time; no batch id means no dedupe.
	ev := map[string]any{"events": []map[string]any{{"event_id": "01a2895a-a1de-73b9-89f0-8cfd6fef5605", "type": "video_start", "client_ts": future}}}
	if code := e.do("POST", "/v1/events", tok, ev, &acc); code != 200 || acc["accepted"] != 1 {
		t.Fatalf("future clock: %d %v", code, acc)
	}
	var ts *time.Time
	must(t, e.st.Pool.QueryRow(context.Background(), `SELECT client_ts FROM events WHERE event_id = '01a2895a-a1de-73b9-89f0-8cfd6fef5605'`).Scan(&ts))
	if ts != nil {
		t.Fatalf("bogus client time kept: %v", ts)
	}
	// A failed insert releases the batch id so the app's retry is accepted.
	batch := map[string]any{"batch_id": "0190a3c4-0000-7000-8000-0000000000ee", "events": []map[string]any{{"event_id": "01a2895a-a1de-73b9-89f0-8cfd6fef5606", "type": "video_start"}}}
	e.exec(`ALTER TABLE events RENAME TO events_gone`)
	if code := e.do("POST", "/v1/events", tok, batch, nil); code != 500 {
		t.Fatalf("insert failing: %d", code)
	}
	e.exec(`ALTER TABLE events_gone RENAME TO events`)
	if code := e.do("POST", "/v1/events", tok, batch, &acc); code != 200 || acc["accepted"] != 1 {
		t.Fatalf("retry after failure: %d %v", code, acc)
	}
}

func TestOTPEndpoints(t *testing.T) {
	e := setup(t)
	// Not configured.
	for _, p := range []string{"/v1/auth/email/start", "/v1/auth/email/verify"} {
		if code, _, b := e.raw("POST", p, "", `{"email":"a@b.co"}`, nil); code != 503 || errCode(b) != "email_signin_unavailable" {
			t.Fatalf("%s off: %d %s", p, code, b)
		}
	}
	_, mail := e.withOTP()
	if code, _, b := e.raw("POST", "/v1/auth/email/start", "", `{"email":"nope"}`, nil); code != 400 || errCode(b) != "bad_email" {
		t.Fatalf("bad email: %d %s", code, b)
	}
	if code, _, b := e.raw("POST", "/v1/auth/email/verify", "", `{"email":"nope","code":"123456"}`, nil); code != 400 || errCode(b) != "bad_email" {
		t.Fatalf("verify bad email: %d %s", code, b)
	}
	if code, _, _ := e.raw("POST", "/v1/auth/email/start", "", `{"email":"learner@example.com"}`, nil); code != 204 {
		t.Fatalf("start: %d", code)
	}
	var out map[string]string
	if code := e.do("POST", "/v1/auth/email/verify", "", map[string]string{"email": "learner@example.com", "code": mail.code("learner@example.com")}, &out); code != 200 || !strings.HasPrefix(out["custom_token"], "custom:") {
		t.Fatalf("verify: %d %v", code, out)
	}
	// Store failures.
	e.api.OTP.Mailer = failMailer{}
	if code, _, _ := e.raw("POST", "/v1/auth/email/start", "", `{"email":"other@example.com"}`, nil); code != 500 {
		t.Fatalf("mailer down: %d", code)
	}
	e.api.OTP.Mailer = mail
	// The send cap.
	var last int
	for i := 0; i < 10; i++ {
		last, _, _ = e.raw("POST", "/v1/auth/email/start", "", `{"email":"spam@example.com"}`, nil)
	}
	if last != 429 {
		t.Fatalf("send cap: %d", last)
	}
	e.exec(`DROP TABLE email_otps CASCADE`)
	if code, _, _ := e.raw("POST", "/v1/auth/email/verify", "", `{"email":"x@example.com","code":"123456"}`, nil); code != 500 {
		t.Fatalf("verify store down: %d", code)
	}
}

type failMailer struct{}

func (failMailer) SendCode(context.Context, string, string) error { return errors.New("smtp down") }

var _ auth.Mailer = failMailer{}

func TestEdgeTranscriptFlow(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	q := asynq.NewClient(asynq.RedisClientOpt{Addr: e.rdb.Options().Addr, DB: e.rdb.Options().DB})
	defer q.Close()
	e.api.Pipeline = &pipeline.Pipeline{Store: e.st, Queue: q}
	_, err := e.st.UpsertVideoMeta(ctx, store.VideoMeta{ID: "videdge0001", ChannelID: "UCtest00000000000000000a", Title: "E",
		PublishedAt: time.Now(), DurationSec: 200}, "discovered", "")
	must(t, err)
	must(t, e.st.QueueVideo(ctx, "videdge0001", 10))
	if code := e.do("POST", "/internal/edge/lease", "edge-secret", map[string]string{"agent": ""}, nil); code != 400 {
		t.Fatalf("no agent: %d", code)
	}
	var job store.LeasedVideo
	if code := e.do("POST", "/internal/edge/lease", "edge-secret", map[string]string{"agent": "a"}, &job); code != 200 || job.ID != "videdge0001" {
		t.Fatalf("lease: %d %+v", code, job)
	}
	tr := stt.Transcript{Model: "whisper", Language: "en",
		Words:    []segment.Word{{W: "Hello", S: 0, E: 0.5}, {W: "there.", S: 0.5, E: 1}},
		Segments: []segment.Segment{{Text: "Hello there.", S: 0, E: 1}}}
	post := func(id, agent string, t stt.Transcript) int {
		return e.do("POST", "/internal/edge/jobs/"+id+"/transcript", "edge-secret", map[string]any{"agent": agent, "transcript": t}, nil)
	}
	if code := post("bad!", "a", tr); code != 400 {
		t.Fatalf("bad id: %d", code)
	}
	if code := post("videdge0001", "a", stt.Transcript{}); code != 400 {
		t.Fatalf("empty transcript: %d", code)
	}
	if code := post("videdge0001", "b", tr); code != 409 {
		t.Fatalf("not the lease owner: %d", code)
	}
	if code := post("videdge0001", "a", tr); code != 204 {
		t.Fatalf("transcript: %d", code)
	}
	var status string
	must(t, e.st.Pool.QueryRow(ctx, `SELECT status FROM videos WHERE id = 'videdge0001'`).Scan(&status))
	if status != "transcribed" {
		t.Fatalf("status %s", status)
	}
	ins := asynq.NewInspector(asynq.RedisClientOpt{Addr: e.rdb.Options().Addr, DB: e.rdb.Options().DB})
	defer ins.Close()
	tasks, _ := ins.ListPendingTasks(pipeline.QueueDefault)
	if len(tasks) != 1 || tasks[0].Type != pipeline.TaskProcessVideo {
		t.Fatalf("process task not queued: %+v", tasks)
	}
	// A non-English audio track rejects the video.
	_, err = e.st.UpsertVideoMeta(ctx, store.VideoMeta{ID: "videdge0002", ChannelID: "UCtest00000000000000000a", Title: "F",
		PublishedAt: time.Now(), DurationSec: 200}, "discovered", "")
	must(t, err)
	must(t, e.st.QueueVideo(ctx, "videdge0002", 10))
	e.do("POST", "/internal/edge/lease", "edge-secret", map[string]string{"agent": "a"}, nil)
	fr := tr
	fr.Language = "fr"
	if code := post("videdge0002", "a", fr); code != 204 {
		t.Fatalf("french: %d", code)
	}
	must(t, e.st.Pool.QueryRow(ctx, `SELECT status FROM videos WHERE id = 'videdge0002'`).Scan(&status))
	if status != "rejected" {
		t.Fatalf("french video %s", status)
	}
	// Queueing the processing fails: the sweep catches up, the agent sees a 500.
	_, err = e.st.UpsertVideoMeta(ctx, store.VideoMeta{ID: "videdge0003", ChannelID: "UCtest00000000000000000a", Title: "G",
		PublishedAt: time.Now(), DurationSec: 200}, "discovered", "")
	must(t, err)
	must(t, e.st.QueueVideo(ctx, "videdge0003", 10))
	e.do("POST", "/internal/edge/lease", "edge-secret", map[string]string{"agent": "a"}, nil)
	q.Close()
	if code := post("videdge0003", "a", tr); code != 500 {
		t.Fatalf("enqueue failing: %d", code)
	}
	// Database failures.
	if code := e.do("POST", "/internal/edge/jobs/bad!/fail", "edge-secret", map[string]any{"agent": "a"}, nil); code != 400 {
		t.Fatalf("fail bad id: %d", code)
	}
	e.exec(`ALTER TABLE transcripts RENAME TO transcripts_gone`)
	if code := post("videdge0001", "a", tr); code != 500 && code != 409 {
		t.Fatalf("store failing: %d", code)
	}
	e.exec(`DROP TABLE videos CASCADE`)
	for _, p := range []string{"/internal/edge/lease", "/internal/edge/jobs/videdge0001/fail"} {
		if code := e.do("POST", p, "edge-secret", map[string]any{"agent": "a"}, nil); code != 500 {
			t.Errorf("%s store down: %d", p, code)
		}
	}
	if code := post("videdge0001", "a", tr); code != 500 {
		t.Fatalf("transcript store down: %d", code)
	}
}

func TestTopicsETagAndReady(t *testing.T) {
	e := setup(t)
	code, h, _ := e.raw("GET", "/v1/public/sitemap", "", "", nil)
	if code != 200 || h.Get("ETag") == "" {
		t.Fatalf("sitemap: %d %v", code, h)
	}
	if code, _, _ := e.raw("GET", "/v1/public/sitemap", "", "", map[string]string{"If-None-Match": h.Get("ETag")}); code != 304 {
		t.Fatalf("revalidation: %d", code)
	}
	var ready map[string]string
	if code := e.do("GET", "/readyz", "", nil, &ready); code != 200 || ready["status"] != "ready" {
		t.Fatalf("ready: %d %v", code, ready)
	}
	e.rdb.Close()
	if code, _, b := e.raw("GET", "/readyz", "", "", nil); code != 503 || errCode(b) != "redis_unavailable" {
		t.Fatalf("redis down: %d %s", code, b)
	}
}

func TestMiddleware(t *testing.T) {
	e := setup(t)
	// Panics become a 500 JSON answer.
	s := &Server{Log: e.api.Log}
	h := s.recoverer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) { panic("boom") }))
	rec := newRecorder()
	h.ServeHTTP(rec, mustReq("GET", "/x"))
	if rec.code != 500 || errCode(rec.body.Bytes()) != "internal" {
		t.Fatalf("panic: %d %s", rec.code, rec.body.String())
	}
	// CORS preflight for an allowed origin.
	s = &Server{Cfg: e.api.Cfg}
	s.Cfg.CORSOrigins = []string{"https://app.example"}
	h = s.cors(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(200) }))
	rec = newRecorder()
	req := mustReq("OPTIONS", "/v1/me")
	req.Header.Set("Origin", "https://app.example")
	h.ServeHTTP(rec, req)
	if rec.code != 204 || rec.header.Get("Access-Control-Allow-Origin") != "https://app.example" {
		t.Fatalf("preflight: %d %v", rec.code, rec.header)
	}
	rec = newRecorder()
	req = mustReq("GET", "/v1/me")
	req.Header.Set("Origin", "https://evil.example")
	h.ServeHTTP(rec, req)
	if rec.header.Get("Access-Control-Allow-Origin") != "" {
		t.Fatal("unknown origin allowed")
	}
	// The internal error helper stays silent on a cancelled request.
	rec = newRecorder()
	e.api.internal(rec, mustReq("GET", "/x"), context.Canceled)
	if rec.code != 0 {
		t.Fatalf("cancelled request answered %d", rec.code)
	}
	if clientIP(&http.Request{RemoteAddr: "no-port"}) != "no-port" {
		t.Fatal("clientIP without port")
	}
	if clip("abc", 2) != "ab" {
		t.Fatal("clip")
	}
}

type recorder struct {
	header http.Header
	body   bytes.Buffer
	code   int
}

func newRecorder() *recorder                    { return &recorder{header: http.Header{}} }
func (r *recorder) Header() http.Header         { return r.header }
func (r *recorder) Write(b []byte) (int, error) { return r.body.Write(b) }
func (r *recorder) WriteHeader(c int)           { r.code = c }

func mustReq(method, path string) *http.Request {
	r, _ := http.NewRequest(method, path, nil)
	return r
}
