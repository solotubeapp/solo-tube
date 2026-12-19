package httpapi

import (
	"context"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
)

func TestWordRequestValidation(t *testing.T) {
	e := setup(t)
	const tok = "dev:wordval"
	days := make([]string, maxActivityDays+1)
	for i := range days {
		days[i] = `{"day":"2026-01-01"}`
	}
	for _, c := range []struct {
		method, path, body string
		status             int
		code               string
	}{
		{"PUT", "/v1/words/commute", `{"word":"` + strings.Repeat("w", 65) + `"}`, 400, "bad_word"},
		{"PUT", "/v1/words/commute", `{"sentence":"` + strings.Repeat("s", 1001) + `"}`, 400, "bad_word"},
		{"DELETE", "/v1/words/no%20way!", "", 400, "bad_lemma"},
		{"POST", "/v1/words/reviews", `{"reviews":`, 400, "bad_request"},
		{"POST", "/v1/streak/activity", `{"days":`, 400, "bad_request"},
		{"POST", "/v1/streak/activity", `{"tz_offset":0,"days":[` + strings.Join(days, ",") + `]}`, 413, "too_many_days"},
	} {
		code, _, b := e.raw(c.method, c.path, tok, c.body, nil)
		if code != c.status || errCode(b) != c.code {
			t.Errorf("%s %s: %d %s, want %d %s", c.method, c.path, code, b, c.status, c.code)
		}
	}
}

// A review from a device whose clock runs ahead is stored at the server's time; an
// implausible duration is dropped, not the review.
func TestReviewClockAndDuration(t *testing.T) {
	e := setup(t)
	const tok = "dev:reviewclock"
	now := time.Now()
	if code := e.do("PUT", "/v1/words/commute", tok, wordBody("commute"), nil); code != 200 {
		t.Fatalf("save: %d", code)
	}
	rv := reviewBody(uuid.New(), "commute", 3, now.Add(48*time.Hour), 2, 3, 5, now.Add(72*time.Hour))
	rv["duration_ms"] = 7_200_000
	var acc map[string]int
	if code := e.do("POST", "/v1/words/reviews", tok, map[string]any{"reviews": []any{rv}}, &acc); code != 200 || acc["accepted"] != 1 {
		t.Fatalf("reviews: %d %v", code, acc)
	}
	var at time.Time
	var dur *int32
	must(t, e.st.Pool.QueryRow(context.Background(), `SELECT reviewed_at, duration_ms FROM word_reviews`).Scan(&at, &dur))
	if at.After(time.Now()) || at.Before(now.Add(-time.Minute)) || dur != nil {
		t.Fatalf("stored at %s duration %v", at, dur)
	}
}

func TestWordStoreFailures(t *testing.T) {
	e := setup(t)
	const tok = "dev:wordfail"
	if code := e.do("PUT", "/v1/words/commute", tok, wordBody("commute"), nil); code != 200 {
		t.Fatalf("save: %d", code)
	}
	for _, c := range []struct {
		name, table, like, method, path, body string
	}{
		{"count", "user_words", "%count(*) FROM user_words%", "GET", "/v1/words", ""},
		{"limit on list", "user_devices", "%SELECT u.premium_until, d.premium_at%", "GET", "/v1/words", ""},
		{"limit on save", "user_devices", "%SELECT u.premium_until, d.premium_at%", "PUT", "/v1/words/zebra", `{"word":"zebra"}`},
	} {
		t.Run(c.name, func(t *testing.T) {
			defer e.failQuery(c.table, c.like)()
			if code, _, b := e.raw(c.method, c.path, tok, c.body, nil); code != 500 || errCode(b) != "internal" {
				t.Fatalf("%d %s", code, b)
			}
		})
	}
}

func TestSaveWordStoreFailure(t *testing.T) {
	e := setup(t)
	const tok = "dev:savefail"
	e.userID(tok)
	defer e.failWrites("user_words", "INSERT OR UPDATE")()
	if code, _, b := e.raw("PUT", "/v1/words/zebra", tok, `{"word":"zebra"}`, nil); code != 500 || errCode(b) != "internal" {
		t.Fatalf("save: %d %s", code, b)
	}
}
