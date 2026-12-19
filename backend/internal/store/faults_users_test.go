package store_test

import (
	"context"
	"encoding/json"
	"fmt"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/testutil"
)

var bg = context.Background()

// faultEnv is one seeded database shared by a test's scenarios; each scenario makes
// its own users so they do not interfere.
func faultEnv(t *testing.T) *testutil.Env {
	env := testutil.DB(t)
	testutil.SeedCatalog(t, env.Store)
	return env
}

func newUser(t *testing.T, env *testutil.Env, anon bool) uuid.UUID {
	t.Helper()
	id := uuid.New()
	env.Exec(`INSERT INTO users (id, firebase_uid, is_anonymous) VALUES ($1, $2, $3)`, id, "fb-"+id.String(), anon)
	return id
}

func ptr[T any](v T) *T { return &v }

func TestUserStatementFailures(t *testing.T) {
	env := faultEnv(t)
	vid := testutil.VideoIDs[0]
	t.Run("UpdateProfile", func(t *testing.T) {
		u := newUser(t, env, false)
		eachFailure(t, env, func(st *store.Store) error {
			return st.UpdateProfile(bg, u, store.ProfileUpdate{Level: ptr(float32(4)), Topics: []int16{1, 2}})
		})
	})
	t.Run("AdjustLevel", func(t *testing.T) {
		u := newUser(t, env, false)
		testutil.Must(t, env.Store.AdjustLevel(bg, u, -3))
		var lvl float32
		testutil.Must(t, env.Pool.QueryRow(bg, `SELECT level FROM users WHERE id = $1`, u).Scan(&lvl))
		if lvl != 4.75 {
			t.Fatalf("level %v, want 4.75 (clamped step)", lvl)
		}
	})
	t.Run("MergeUsers", func(t *testing.T) {
		into := newUser(t, env, false)
		guest := newUser(t, env, true)
		env.Exec(`INSERT INTO subscriptions (platform, original_id, user_id, product_id, status, expires_at, updated_at, state_at)
			VALUES ('apple', $1, $2, 'premium', 'active', now() + interval '30 days', now(), now())`, "orig-"+guest.String(), guest)
		eachFailure(t, env, func(st *store.Store) error { return st.MergeUsers(bg, guest, into) })
		// A guest without a subscription.
		guest = newUser(t, env, true)
		eachFailure(t, env, func(st *store.Store) error { return st.MergeUsers(bg, guest, into) })
		// Same user: nothing to do; a signed-in "guest" is refused.
		testutil.Must(t, env.Store.MergeUsers(bg, into, into))
		if err := env.Store.UpdateProfile(bg, uuid.New(), store.ProfileUpdate{}); err != store.ErrNotFound {
			t.Fatalf("unknown user: %v", err)
		}
		if err := env.Store.MergeUsers(bg, newUser(t, env, false), into); err == nil {
			t.Fatal("merged a signed-in account")
		}
	})
	t.Run("DeleteUser", func(t *testing.T) {
		u := newUser(t, env, false)
		eachFailure(t, env, func(st *store.Store) error { return st.DeleteUser(bg, u) })
	})
	t.Run("SaveWord", func(t *testing.T) {
		u := newUser(t, env, false)
		entry := json.RawMessage(`{"w":"zebra"}`)
		eachFailure(t, env, func(st *store.Store) error {
			_, err := st.SaveWord(bg, u, store.WordInput{Lemma: "zebra", Lang: "vi", Word: "zebras", Entry: entry, VideoID: vid, Legacy: true}, 10)
			return err
		})
		eachFailure(t, env, func(st *store.Store) error { _, err := st.WordsSince(bg, u, 0, 10); return err })
	})
	t.Run("ApplyReviews", func(t *testing.T) {
		u := newUser(t, env, false)
		_, err := env.Store.SaveWord(bg, u, store.WordInput{Lemma: "zebra", Lang: "vi", Word: "zebra", Entry: json.RawMessage(`{}`)}, 0)
		testutil.Must(t, err)
		now := time.Now()
		eachFailure(t, env, func(st *store.Store) error {
			_, err := st.ApplyReviews(bg, u, []store.Review{{ID: uuid.New(), Lemma: "zebra", Rating: 3, ReviewedAt: now,
				Card: store.Card{State: store.CardReview, Stability: ptr(2.0), Difficulty: ptr(5.0), Due: now.Add(48 * time.Hour)}}})
			return err
		})
		if n, err := env.Store.ApplyReviews(bg, u, nil); n != 0 || err != nil {
			t.Fatalf("no reviews: %d %v", n, err)
		}
	})
	t.Run("DeleteWord", func(t *testing.T) {
		u := newUser(t, env, false)
		_, err := env.Store.SaveWord(bg, u, store.WordInput{Lemma: "zebra", Lang: "vi", Word: "zebra", Entry: json.RawMessage(`{}`)}, 0)
		testutil.Must(t, err)
		eachFailure(t, env, func(st *store.Store) error { return st.DeleteWord(bg, u, "zebra") })
	})
	t.Run("RecordActivity", func(t *testing.T) {
		u := newUser(t, env, false)
		today := time.Now().UTC().Truncate(24 * time.Hour)
		eachFailure(t, env, func(st *store.Store) error {
			return st.RecordActivity(bg, u, []store.ActivityDay{{Day: today, WatchSec: 600, Reviews: 20}})
		})
		testutil.Must(t, env.Store.RecordActivity(bg, u, nil))
		eachFailure(t, env, func(st *store.Store) error {
			days, err := st.ActiveDays(bg, u)
			if err == nil && len(days) != 1 {
				return fmt.Errorf("active days %v", days)
			}
			return err
		})
	})
}
