package httpapi

import (
	"context"
	"fmt"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// Review findings #3, #4 and #11: the words sync cursor, grandfathered (wave 1)
// words and the Free cap on guest merges.

func userID(t *testing.T, e *env, token string) uuid.UUID {
	t.Helper()
	// Any authenticated request creates the user.
	e.do("GET", "/v1/words?limit=1", token, nil, nil)
	id, err := e.st.UserIDByFirebaseUID(context.Background(), token)
	must(t, err)
	return id
}

func legacyBody(savedAt time.Time) map[string]any {
	b := wordBody("x")
	b["saved_at"] = savedAt.UTC().Format(time.RFC3339)
	b["legacy"] = true
	return b
}

// waitFor polls cond until it holds or the deadline passes.
func waitFor(t *testing.T, what string, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for !cond() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

// A change whose rev was taken before another change's rev, but which commits after
// it, must never be skipped by a pull made in between. Transaction 1 (ApplyReviews)
// takes a rev for "alpha" and then stalls before commit (its second review's insert
// waits on a conflicting uncommitted insert held by the test). Transaction 2
// (SaveWord "gamma") would take a later rev and commit first; with the per-user words
// lock it waits for transaction 1 instead, so the cursor of a pull made meanwhile
// cannot pass alpha's rev.
func TestWordsCursorCannotSkip(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	const u = "dev:cursor"
	uid := userID(t, e, u)
	now := time.Now().UTC()
	for _, l := range []string{"alpha", "beta"} {
		if _, err := e.st.SaveWord(ctx, uid, store.WordInput{Lemma: l, Lang: "vi", SavedAt: now}, 0); err != nil {
			t.Fatal(err)
		}
	}
	base, err := e.st.WordsSince(ctx, uid, 0, 100)
	must(t, err)
	cursor := base[len(base)-1].Rev

	// The test's uncommitted review row that transaction 1 will wait on.
	blocker, err := e.st.Pool.Begin(ctx)
	must(t, err)
	defer blocker.Rollback(ctx) //nolint:errcheck
	stalled := uuid.New()
	_, err = blocker.Exec(ctx, `INSERT INTO word_reviews (id, user_id, lemma, rating, reviewed_at, card_state, stability, difficulty, due)
		VALUES ($1, $2, 'beta', 3, now(), 2, 1, 5, now())`, stalled, uid)
	must(t, err)

	card := store.Card{State: store.CardReview, Due: now.Add(48 * time.Hour)}
	reviewsDone := make(chan error, 1)
	go func() {
		_, err := e.st.ApplyReviews(ctx, uid, []store.Review{
			{ID: uuid.New(), Lemma: "alpha", Rating: 3, ReviewedAt: now, Card: card},
			{ID: stalled, Lemma: "beta", Rating: 3, ReviewedAt: now, Card: card},
		})
		reviewsDone <- err
	}()
	waiting := func(event string) func() bool {
		return func() bool {
			var n int
			must(t, e.st.Pool.QueryRow(ctx, `SELECT count(*) FROM pg_stat_activity WHERE wait_event_type = 'Lock' AND wait_event = $1`, event).Scan(&n))
			return n > 0
		}
	}
	waitFor(t, "transaction 1 to stall holding alpha's rev", waiting("transactionid"))

	saveDone := make(chan error, 1)
	go func() {
		_, err := e.st.SaveWord(ctx, uid, store.WordInput{Lemma: "gamma", Lang: "vi", SavedAt: now}, 0)
		saveDone <- err
	}()
	// Transaction 2 must queue behind transaction 1 (before the fix it committed here).
	select {
	case err := <-saveDone:
		t.Fatalf("SaveWord committed while an earlier rev was in flight (err=%v)", err)
	case <-time.After(300 * time.Millisecond):
	}
	waitFor(t, "SaveWord to wait on the words lock", waiting("advisory"))

	// A pull made now sees neither change and keeps its cursor.
	mid, err := e.st.WordsSince(ctx, uid, cursor, 100)
	must(t, err)
	if len(mid) != 0 {
		t.Fatalf("pull during the stall returned %d rows: %+v", len(mid), mid)
	}

	must(t, blocker.Rollback(ctx))
	must(t, <-reviewsDone)
	must(t, <-saveDone)

	// Following the cursor protocol from the pull made in between sees every change.
	got := map[string]int64{}
	for c := cursor; ; {
		page, err := e.st.WordsSince(ctx, uid, c, 1)
		must(t, err)
		if len(page) == 0 {
			break
		}
		got[page[0].Lemma] = page[0].Rev
		c = page[0].Rev
	}
	if _, ok := got["alpha"]; !ok {
		t.Fatalf("alpha's review was skipped by the cursor: %v", got)
	}
	if _, ok := got["gamma"]; !ok || got["alpha"] >= got["gamma"] {
		t.Fatalf("revs not in commit order: %v", got)
	}
}

// Every words writer takes the same per-user lock: a delete, a review batch and a
// merge into the account wait while it is held.
func TestWordsWritersShareLock(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	uid := userID(t, e, "dev:lockers")
	guest := userID(t, e, "dev:anon-lockers")
	holder, err := e.st.Pool.Begin(ctx)
	must(t, err)
	defer holder.Rollback(ctx) //nolint:errcheck
	_, err = holder.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtextextended('words:' || $1::text, 0))`, uid)
	must(t, err)
	done := make(chan string, 3)
	report := func(name string, err error) {
		if err != nil {
			t.Errorf("%s: %v", name, err)
		}
		done <- name
	}
	go func() { report("delete", e.st.DeleteWord(ctx, uid, "nothing")) }()
	go func() {
		_, err := e.st.ApplyReviews(ctx, uid, []store.Review{{ID: uuid.New(), Lemma: "nothing", Rating: 3, ReviewedAt: time.Now()}})
		report("reviews", err)
	}()
	go func() { report("merge", e.st.MergeUsers(ctx, guest, uid)) }()
	select {
	case w := <-done:
		t.Fatalf("%s did not wait for the words lock", w)
	case <-time.After(300 * time.Millisecond):
	}
	must(t, holder.Commit(ctx))
	for range 3 {
		select {
		case <-done:
		case <-time.After(5 * time.Second):
			t.Fatal("writers still blocked after the lock was released")
		}
	}
}

// Wave 1 words uploaded once (legacy) are kept past the Free cap; new saves are not.
func TestWordsLegacyGrandfathered(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	const u = "dev:wave1"
	old := time.Now().AddDate(0, -2, 0)
	for i := range store.FreeSavedWords + 10 {
		var er apiError
		if code := e.do("PUT", fmt.Sprintf("/v1/words/legacy%02d", i), u, legacyBody(old), &er); code != 200 {
			t.Fatalf("legacy word %d: %d %+v", i, code, er)
		}
	}
	var page wordsPage
	e.do("GET", "/v1/words?limit=1", u, nil, &page)
	if page.Count != store.FreeSavedWords+10 {
		t.Fatalf("count after legacy upload = %d", page.Count)
	}
	// A new save is still capped, legacy flag or not when the word is new.
	var er apiError
	if code := e.do("PUT", "/v1/words/brandnew", u, wordBody("x"), &er); code != 403 || er.Error.Code != "word_limit" {
		t.Fatalf("new save over the cap: %d %+v", code, er)
	}
	// The upload began three hours ago: a word saved just now is not a wave 1 word.
	_, err := e.st.Pool.Exec(ctx, `UPDATE users SET legacy_words_at = now() - interval '3 hours' WHERE firebase_uid = 'dev:wave1'`)
	must(t, err)
	if code := e.do("PUT", "/v1/words/brandnew", u, legacyBody(time.Now()), &er); code != 403 {
		t.Fatalf("legacy flag on a word saved after the upload began: %d", code)
	}
	if code := e.do("PUT", "/v1/words/oldtimer", u, legacyBody(old), nil); code != 200 {
		t.Fatalf("legacy word inside the window: %d", code)
	}
	// Updating a grandfathered word is not a new word.
	if code := e.do("PUT", "/v1/words/legacy00", u, wordBody("y"), nil); code != 200 {
		t.Fatalf("update grandfathered word: %d", code)
	}
	// The allowance window closes.
	_, err = e.st.Pool.Exec(ctx, `UPDATE users SET legacy_words_at = now() - interval '8 days' WHERE firebase_uid = 'dev:wave1'`)
	must(t, err)
	if code := e.do("PUT", "/v1/words/legacylate", u, legacyBody(old.AddDate(0, 0, -30)), nil); code != 403 {
		t.Fatalf("legacy upload after the window: %d", code)
	}
	// Under the cap, a legacy word is an ordinary save.
	if code := e.do("PUT", "/v1/words/fresh", "dev:wave1b", legacyBody(old), nil); code != 200 {
		t.Fatalf("legacy save under the cap: %d", code)
	}
}

// The legacy allowance stops at LegacyWordsMax words.
func TestWordsLegacyCeiling(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	const u = "dev:hoarder"
	uid := userID(t, e, u)
	_, err := e.st.Pool.Exec(ctx, `INSERT INTO user_words (user_id, lemma) SELECT $1, 'bulk' || g FROM generate_series(1, $2::int) g`,
		uid, store.LegacyWordsMax-1)
	must(t, err)
	old := time.Now().AddDate(0, -1, 0)
	if code := e.do("PUT", "/v1/words/last", u, legacyBody(old), nil); code != 200 {
		t.Fatalf("legacy word up to the ceiling: %d", code)
	}
	if code := e.do("PUT", "/v1/words/beyond", u, legacyBody(old), nil); code != 403 {
		t.Fatalf("legacy word past the ceiling: %d", code)
	}
}

func liveLemmas(t *testing.T, e *env, uid uuid.UUID) map[string]bool {
	t.Helper()
	rows, err := e.st.WordsSince(context.Background(), uid, 0, 10_000)
	must(t, err)
	out := map[string]bool{}
	for _, w := range rows {
		if !w.Deleted {
			out[w.Lemma] = true
		}
	}
	return out
}

func seedWords(t *testing.T, e *env, uid uuid.UUID, prefix string, n int, newestFirst time.Time) {
	t.Helper()
	_, err := e.st.Pool.Exec(context.Background(), `INSERT INTO user_words (user_id, lemma, saved_at)
		SELECT $1, $2 || lpad(g::text, 3, '0'), $4::timestamptz - g * interval '1 minute' FROM generate_series(1, $3::int) g`,
		uid, prefix, n, newestFirst)
	must(t, err)
}

// A Free account cannot add two lists up past the cap through guest merges, but
// keeps the larger of its own list and the guest's (grandfathered words included).
func TestMergeWordsFreeCap(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	now := time.Now().UTC()

	// Full account + guest with new words: nothing new comes in, shared words update.
	acct := userID(t, e, "dev:fullacct")
	guest := userID(t, e, "dev:anon-full")
	seedWords(t, e, acct, "a", store.FreeSavedWords, now.Add(-time.Hour))
	seedWords(t, e, guest, "g", 10, now)
	_, err := e.st.Pool.Exec(ctx, `INSERT INTO user_words (user_id, lemma, word, saved_at, last_review) VALUES ($1, 'a001', 'guest form', $2, $2)`, guest, now)
	must(t, err)
	must(t, e.st.MergeUsers(ctx, guest, acct))
	live := liveLemmas(t, e, acct)
	if len(live) != store.FreeSavedWords {
		t.Fatalf("full account after merge has %d words", len(live))
	}
	ws, _ := e.st.WordsSince(ctx, acct, 0, 1000)
	for _, w := range ws {
		if w.Lemma == "a001" && w.Word != "guest form" {
			t.Fatalf("shared word not updated by the newer guest copy: %+v", w)
		}
	}

	// Room for 40 of the guest's 45: the most recently used ones win.
	acct2 := userID(t, e, "dev:smallacct")
	guest2 := userID(t, e, "dev:anon-small")
	seedWords(t, e, acct2, "a", 10, now.Add(-time.Hour))
	seedWords(t, e, guest2, "g", 45, now)
	must(t, e.st.MergeUsers(ctx, guest2, acct2))
	live = liveLemmas(t, e, acct2)
	if len(live) != store.FreeSavedWords || !live["g001"] || !live["g040"] || live["g041"] {
		t.Fatalf("merged %d words (g001=%v g040=%v g041=%v)", len(live), live["g001"], live["g040"], live["g041"])
	}

	// A guest's grandfathered list larger than the cap is kept whole.
	acct3 := userID(t, e, "dev:emptyacct")
	guest3 := userID(t, e, "dev:anon-big")
	seedWords(t, e, guest3, "g", 120, now)
	must(t, e.st.MergeUsers(ctx, guest3, acct3))
	if n := len(liveLemmas(t, e, acct3)); n != 120 {
		t.Fatalf("grandfathered guest list merged to %d words", n)
	}

	// Premium: no cap.
	acct4 := userID(t, e, "dev:premacct")
	guest4 := userID(t, e, "dev:anon-prem")
	_, err = e.st.Pool.Exec(ctx, `UPDATE users SET premium_until = now() + interval '1 year' WHERE id = $1`, acct4)
	must(t, err)
	seedWords(t, e, acct4, "a", 50, now)
	seedWords(t, e, guest4, "g", 50, now)
	must(t, e.st.MergeUsers(ctx, guest4, acct4))
	if n := len(liveLemmas(t, e, acct4)); n != 100 {
		t.Fatalf("premium merge kept %d words", n)
	}
}
