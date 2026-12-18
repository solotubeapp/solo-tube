package httpapi

import (
	"context"
	"fmt"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

type wordsPage struct {
	Items []struct {
		Lemma    string `json:"lemma"`
		Word     string `json:"word"`
		Sentence string `json:"sentence"`
		VideoID  string `json:"video_id"`
		Entry    struct {
			Meaning string `json:"meaning"`
		} `json:"entry"`
		Card struct {
			State      int        `json:"state"`
			Stability  *float64   `json:"stability"`
			Difficulty *float64   `json:"difficulty"`
			Due        time.Time  `json:"due"`
			LastReview *time.Time `json:"last_review"`
			Reps       int        `json:"reps"`
		} `json:"card"`
		Rev     int64 `json:"rev"`
		Deleted bool  `json:"deleted"`
	} `json:"items"`
	Cursor  string `json:"cursor"`
	HasMore bool   `json:"has_more"`
	Count   int    `json:"count"`
	Limit   *int   `json:"limit"`
}

func wordBody(meaning string) map[string]any {
	return map[string]any{
		"word": "commuting", "lang": "vi", "sentence": "My daily commute costs more than my lunch.", "video_id": "vid00000001", "at": 12.5,
		"saved_at": time.Now().UTC().Format(time.RFC3339), "entry": map[string]any{"lemma": "commute", "meaning": meaning, "pos": "noun"},
	}
}

func reviewBody(id uuid.UUID, lemma string, rating int, at time.Time, state int, stability, difficulty float64, due time.Time) map[string]any {
	return map[string]any{"id": id, "lemma": lemma, "rating": rating, "reviewed_at": at.UTC().Format(time.RFC3339Nano), "duration_ms": 1800,
		"card": map[string]any{"state": state, "step": nil, "stability": stability, "difficulty": difficulty, "due": due.UTC().Format(time.RFC3339Nano), "reps": 1, "lapses": 0}}
}

func TestWordsSync(t *testing.T) {
	e := setup(t)
	const alice = "dev:alice"

	if code := e.do("GET", "/v1/words", "", nil, nil); code != 401 {
		t.Fatalf("no token: %d", code)
	}
	if code := e.do("PUT", "/v1/words/commute", "", wordBody("x"), nil); code != 401 {
		t.Fatalf("no token put: %d", code)
	}
	var page wordsPage
	if code := e.do("GET", "/v1/words", alice, nil, &page); code != 200 || len(page.Items) != 0 || page.Cursor != "0" || page.Limit == nil || *page.Limit != 50 {
		t.Fatalf("empty list: %d %+v", code, page)
	}

	// Save, then a retried save: one word, and the retry does not bump the cursor.
	if code := e.do("PUT", "/v1/words/Commute", alice, wordBody("quãng đường đi làm"), nil); code != 200 {
		t.Fatalf("put: %d", code)
	}
	e.do("GET", "/v1/words", alice, nil, &page)
	if len(page.Items) != 1 || page.Items[0].Lemma != "commute" || page.Items[0].Entry.Meaning != "quãng đường đi làm" || page.Count != 1 {
		t.Fatalf("saved word: %+v", page)
	}
	if page.Items[0].Card.State != 1 || page.Items[0].Card.Stability != nil {
		t.Fatalf("new card state: %+v", page.Items[0].Card)
	}
	cursor := page.Cursor
	if code := e.do("PUT", "/v1/words/commute", alice, wordBody("quãng đường đi làm"), nil); code != 200 {
		t.Fatalf("retry put: %d", code)
	}
	e.do("GET", "/v1/words?since="+cursor, alice, nil, &page)
	if len(page.Items) != 0 || page.Cursor != cursor {
		t.Fatalf("unchanged retry produced a delta: %+v", page)
	}

	// Validation.
	for _, c := range []struct {
		path string
		body map[string]any
	}{
		{"/v1/words/%20", wordBody("x")},
		{"/v1/words/commute", map[string]any{"video_id": "bad"}},
		{"/v1/words/commute", map[string]any{"lang": "fr"}},
		{"/v1/words/commute", map[string]any{"entry": []int{1}}},
		{"/v1/words/commute", map[string]any{"at": -1}},
	} {
		if code := e.do("PUT", c.path, alice, c.body, nil); code != 400 {
			t.Fatalf("PUT %s %v: %d, want 400", c.path, c.body, code)
		}
	}
	if code := e.do("GET", "/v1/words?since=abc", alice, nil, nil); code != 400 {
		t.Fatalf("bad cursor: %d", code)
	}

	// Reviews: idempotent by id, newest review wins, values clamped.
	now := time.Now().UTC()
	r1 := uuid.New()
	batch := map[string]any{"reviews": []any{
		reviewBody(r1, "commute", 3, now.Add(-time.Minute), 2, 2.3065, 2.118, now.Add(48*time.Hour)),
		reviewBody(uuid.Nil, "commute", 3, now, 2, 1, 1, now),   // no id: rejected
		reviewBody(uuid.New(), "commute", 9, now, 2, 1, 1, now), // bad rating: rejected
	}}
	var acc map[string]int
	if code := e.do("POST", "/v1/words/reviews", alice, batch, &acc); code != 200 || acc["accepted"] != 1 || acc["rejected"] != 2 {
		t.Fatalf("reviews: %d %v", code, acc)
	}
	if code := e.do("POST", "/v1/words/reviews", alice, batch, &acc); code != 200 || acc["accepted"] != 0 {
		t.Fatalf("retried batch applied again: %d %v", code, acc)
	}
	// An older review arriving late is logged but does not move the card back.
	old := map[string]any{"reviews": []any{reviewBody(uuid.New(), "commute", 1, now.Add(-time.Hour), 3, 0.5, 9, now.Add(-time.Hour))}}
	e.do("POST", "/v1/words/reviews", alice, old, &acc)
	// A newer review with out-of-range values is clamped.
	newer := map[string]any{"reviews": []any{reviewBody(uuid.New(), "commute", 3, now, 2, 1e9, -4, now.AddDate(500, 0, 0))}}
	e.do("POST", "/v1/words/reviews", alice, newer, &acc)
	e.do("GET", "/v1/words", alice, nil, &page)
	c := page.Items[0].Card
	if c.State != 2 || c.Stability == nil || *c.Stability != 36500 || *c.Difficulty != 1 || c.Reps != 2 {
		t.Fatalf("card after reviews: %+v", c)
	}
	if c.Due.After(now.AddDate(101, 0, 0)) || c.LastReview == nil || c.LastReview.Before(now.Add(-time.Second)) {
		t.Fatalf("due/last review not clamped: %+v", c)
	}
	var n int
	must(t, e.st.Pool.QueryRow(context.Background(), `SELECT count(*) FROM word_reviews`).Scan(&n))
	if n != 3 {
		t.Fatalf("review log rows = %d, want 3", n)
	}
	big := make([]any, 201)
	for i := range big {
		big[i] = reviewBody(uuid.New(), "commute", 3, now, 2, 1, 1, now)
	}
	if code := e.do("POST", "/v1/words/reviews", alice, map[string]any{"reviews": big}, nil); code != 413 {
		t.Fatalf("oversized batch: %d", code)
	}

	// Delete is a tombstone in the delta, idempotent, and saving again restores the card.
	e.do("GET", "/v1/words", alice, nil, &page)
	cursor = page.Cursor
	for range 2 {
		if code := e.do("DELETE", "/v1/words/commute", alice, nil, nil); code != 204 {
			t.Fatalf("delete: %d", code)
		}
	}
	e.do("GET", "/v1/words?since="+cursor, alice, nil, &page)
	if len(page.Items) != 1 || !page.Items[0].Deleted || page.Count != 0 {
		t.Fatalf("tombstone: %+v", page)
	}
	e.do("PUT", "/v1/words/commute", alice, wordBody("quãng đường đi làm"), nil)
	e.do("GET", "/v1/words", alice, nil, &page)
	if len(page.Items) != 1 || page.Items[0].Deleted || page.Items[0].Card.State != 2 {
		t.Fatalf("re-saved word lost its card: %+v", page)
	}

	// Paging: limit + has_more + cursor.
	for i := range 3 {
		e.do("PUT", fmt.Sprintf("/v1/words/word%d", i), alice, wordBody("x"), nil)
	}
	e.do("GET", "/v1/words?limit=2", alice, nil, &page)
	if len(page.Items) != 2 || !page.HasMore {
		t.Fatalf("page 1: %+v", page)
	}
	e.do("GET", "/v1/words?limit=2&since="+page.Cursor, alice, nil, &page)
	if len(page.Items) != 2 || page.HasMore {
		t.Fatalf("page 2: %+v", page)
	}

	// Another user sees nothing of alice's.
	if code := e.do("GET", "/v1/words", "dev:bob", nil, &page); code != 200 || len(page.Items) != 0 {
		t.Fatalf("bob sees alice's words: %+v", page)
	}
}

func TestWordsFreeCap(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	const u = "dev:capped"
	for i := range store.FreeSavedWords {
		if code := e.do("PUT", fmt.Sprintf("/v1/words/w%02d", i), u, wordBody("x"), nil); code != 200 {
			t.Fatalf("save %d: %d", i, code)
		}
	}
	var er apiError
	if code := e.do("PUT", "/v1/words/onemore", u, wordBody("x"), &er); code != 403 || er.Error.Code != "word_limit" {
		t.Fatalf("51st word: %d %+v", code, er)
	}
	// Updating a word already saved is not a new word.
	if code := e.do("PUT", "/v1/words/w00", u, wordBody("y"), nil); code != 200 {
		t.Fatalf("update at cap: %d", code)
	}
	// Deleting one frees a slot.
	e.do("DELETE", "/v1/words/w01", u, nil, nil)
	if code := e.do("PUT", "/v1/words/onemore", u, wordBody("x"), nil); code != 200 {
		t.Fatalf("save after delete: %d", code)
	}
	if code := e.do("PUT", "/v1/words/twomore", u, wordBody("x"), nil); code != 403 {
		t.Fatalf("cap after delete: %d", code)
	}
	// Premium lifts the cap.
	_, err := e.st.Pool.Exec(ctx, `UPDATE users SET premium_until = now() + interval '30 days' WHERE firebase_uid = 'dev:capped'`)
	must(t, err)
	if code := e.do("PUT", "/v1/words/twomore", u, wordBody("x"), nil); code != 200 {
		t.Fatalf("premium save: %d", code)
	}
	var page wordsPage
	e.do("GET", "/v1/words", u, nil, &page)
	if page.Limit != nil || page.Count != 51 {
		t.Fatalf("premium list: limit=%v count=%d", page.Limit, page.Count)
	}
}

// Two devices saving at the cap at the same moment cannot both get past it.
func TestWordsCapConcurrent(t *testing.T) {
	e := setup(t)
	const u = "dev:race"
	for i := range store.FreeSavedWords - 1 {
		e.do("PUT", fmt.Sprintf("/v1/words/w%02d", i), u, wordBody("x"), nil)
	}
	var wg sync.WaitGroup
	codes := make([]int, 6)
	for i := range codes {
		wg.Go(func() { codes[i] = e.do("PUT", fmt.Sprintf("/v1/words/race%d", i), u, wordBody("x"), nil) })
	}
	wg.Wait()
	ok := 0
	for _, c := range codes {
		if c == 200 {
			ok++
		}
	}
	var page wordsPage
	e.do("GET", "/v1/words?limit=1", u, nil, &page)
	if ok != 1 || page.Count != store.FreeSavedWords {
		t.Fatalf("concurrent saves at cap: %d succeeded (%v), count %d", ok, codes, page.Count)
	}
}

func TestStreakEndpoints(t *testing.T) {
	e := setup(t)
	const u = "dev:streaker"
	// Hanoi, UTC+7.
	const tz = 420
	now := time.Now().UTC().Add(tz * time.Minute)
	d := func(back int) string { return now.AddDate(0, 0, -back).Format(time.DateOnly) }
	var st store.Streak
	if code := e.do("GET", "/v1/streak?tz_offset=420", u, nil, &st); code != 200 || st.Current != 0 || st.Today != d(0) {
		t.Fatalf("empty streak: %d %+v", code, st)
	}
	body := map[string]any{"tz_offset": tz, "days": []map[string]any{
		{"day": d(4), "reviews": 2},
		{"day": d(3), "watch_sec": 59}, // under a minute: not active
		{"day": d(2), "watch_sec": 61},
		{"day": d(1), "dictation": 1},
	}}
	if code := e.do("POST", "/v1/streak/activity", u, body, &st); code != 200 || st.Current != 2 || st.Best != 2 || st.TodayActive {
		t.Fatalf("after report: %d %+v", code, st)
	}
	// Resending the same totals changes nothing; a smaller total never lowers one.
	e.do("POST", "/v1/streak/activity", u, body, &st)
	e.do("POST", "/v1/streak/activity", u, map[string]any{"tz_offset": tz, "days": []map[string]any{{"day": d(2), "watch_sec": 5}}}, &st)
	if st.Current != 2 || len(st.Days) != 3 {
		t.Fatalf("idempotent report: %+v", st)
	}
	// Day 3 reaches a minute later (two devices, the larger total wins): the runs join.
	e.do("POST", "/v1/streak/activity", u, map[string]any{"tz_offset": tz, "days": []map[string]any{{"day": d(3), "watch_sec": 60}, {"day": d(0), "reviews": 1}}}, &st)
	if st.Current != 5 || st.Best != 5 || !st.TodayActive {
		t.Fatalf("joined run: %+v", st)
	}
	// A learner far west (UTC-10) is still on the previous date for part of the day.
	var west store.Streak
	e.do("GET", "/v1/streak?tz_offset=-600", u, nil, &west)
	if west.Today != time.Now().UTC().Add(-600*time.Minute).Format(time.DateOnly) {
		t.Fatalf("tz offset ignored: %+v", west)
	}
	for _, bad := range []map[string]any{
		{"tz_offset": 2000, "days": []any{}},
		{"days": []map[string]any{{"day": "2020-01-01", "reviews": 1}}},
		{"days": []map[string]any{{"day": "not-a-day", "reviews": 1}}},
		{"days": []map[string]any{{"day": d(0), "reviews": -1}}},
	} {
		if code := e.do("POST", "/v1/streak/activity", u, bad, nil); code != 400 {
			t.Fatalf("bad report %v: %d", bad, code)
		}
	}
	if code := e.do("GET", "/v1/streak?tz_offset=abc", u, nil, nil); code != 400 {
		t.Fatalf("bad tz: %d", code)
	}
	if code := e.do("GET", "/v1/streak", "", nil, nil); code != 401 {
		t.Fatalf("no token: %d", code)
	}
}

// Signing in on a device that had a guest session moves the guest's words, reviews
// and streak days into the account.
func TestMergeMovesWordsAndStreak(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	const guest, acct = "dev:anon-w", "dev:carol"
	now := time.Now().UTC()
	today := now.Format(time.DateOnly)

	// Account: "commute" reviewed long ago, "grind" deleted, "punctual" only here.
	e.do("PUT", "/v1/words/commute", acct, wordBody("account meaning"), nil)
	e.do("POST", "/v1/words/reviews", acct, map[string]any{"reviews": []any{reviewBody(uuid.New(), "commute", 3, now.Add(-48*time.Hour), 2, 2, 5, now)}}, nil)
	e.do("PUT", "/v1/words/grind", acct, wordBody("account grind"), nil)
	e.do("DELETE", "/v1/words/grind", acct, nil, nil)
	e.do("PUT", "/v1/words/punctual", acct, wordBody("đúng giờ"), nil)
	e.do("POST", "/v1/streak/activity", acct, map[string]any{"days": []map[string]any{{"day": today, "watch_sec": 30}}}, nil)

	// Guest: newer review of "commute", "grind" live, "swear by" only here.
	e.do("PUT", "/v1/words/commute", guest, wordBody("guest meaning"), nil)
	e.do("POST", "/v1/words/reviews", guest, map[string]any{"reviews": []any{reviewBody(uuid.New(), "commute", 3, now.Add(-time.Hour), 2, 11, 4, now.Add(240*time.Hour))}}, nil)
	e.do("PUT", "/v1/words/grind", guest, wordBody("guest grind"), nil)
	e.do("PUT", "/v1/words/swear%20by", guest, wordBody("rất tin dùng"), nil)
	e.do("POST", "/v1/streak/activity", guest, map[string]any{"days": []map[string]any{{"day": today, "watch_sec": 45}, {"day": now.AddDate(0, 0, -1).Format(time.DateOnly), "reviews": 3}}}, nil)

	if code := e.do("POST", "/v1/me/merge", acct, map[string]any{"guest_token": guest}, nil); code != 204 {
		t.Fatalf("merge: %d", code)
	}
	var page wordsPage
	e.do("GET", "/v1/words", acct, nil, &page)
	got := map[string]string{}
	stab := map[string]float64{}
	for _, it := range page.Items {
		if !it.Deleted {
			got[it.Lemma] = it.Entry.Meaning
			if it.Card.Stability != nil {
				stab[it.Lemma] = *it.Card.Stability
			}
		}
	}
	want := map[string]string{"commute": "guest meaning", "grind": "guest grind", "punctual": "đúng giờ", "swear by": "rất tin dùng"}
	if fmt.Sprint(got) != fmt.Sprint(want) || stab["commute"] != 11 {
		t.Fatalf("merged words = %v (stability %v), want %v", got, stab, want)
	}
	var reviews int
	must(t, e.st.Pool.QueryRow(ctx, `SELECT count(*) FROM word_reviews r JOIN users u ON u.id = r.user_id WHERE u.firebase_uid = 'dev:carol'`).Scan(&reviews))
	if reviews != 2 {
		t.Fatalf("merged reviews = %d, want 2", reviews)
	}
	var st store.Streak
	e.do("GET", "/v1/streak", acct, nil, &st)
	// Today: max(30, 45) watch seconds is still under a minute; yesterday came from the guest.
	if st.Current != 1 || st.TodayActive || len(st.Days) != 1 {
		t.Fatalf("merged streak: %+v", st)
	}
	var guests int
	must(t, e.st.Pool.QueryRow(ctx, `SELECT count(*) FROM users WHERE firebase_uid = 'dev:anon-w'`).Scan(&guests))
	if guests != 0 {
		t.Fatal("guest user not removed")
	}
}

// Settings accept the flashcard front side preference.
func TestFlashcardFrontSetting(t *testing.T) {
	e := setup(t)
	var out map[string]any
	if code := e.do("PATCH", "/v1/me/settings", "dev:dana", map[string]any{"flashcard_front": "native"}, &out); code != 200 || out["flashcard_front"] != "native" {
		t.Fatalf("flashcard_front: %d %v", code, out)
	}
}
