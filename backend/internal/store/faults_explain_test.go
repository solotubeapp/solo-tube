package store_test

import (
	"encoding/json"
	"errors"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/testutil"
)

func TestExplainStatementFailures(t *testing.T) {
	env := faultEnv(t)
	vid := testutil.VideoIDs[0]
	user := newUser(t, env, false)
	answer := json.RawMessage(`{"a":1}`)
	sess := store.ExplainSession{ID: uuid.New(), UserID: user, IdempotencyKey: "k1", VideoID: vid, CueID: 1, Lang: "vi",
		Sentence: "Hello zebras.", Answer: answer, Free: true}
	t.Run("CreateExplainSession", func(t *testing.T) {
		eachFailure(t, env, func(st *store.Store) error { _, _, err := st.CreateExplainSession(bg, sess, 5); return err })
		// The same line again: the stored session comes back, nothing is counted.
		eachFailure(t, env, func(st *store.Store) error {
			again := sess
			again.ID = uuid.New()
			out, created, err := st.CreateExplainSession(bg, again, 5)
			if err == nil && (created || out.ID != sess.ID) {
				t.Errorf("duplicate: created %v id %v", created, out.ID)
			}
			return err
		})
		// Free uses exhausted.
		other := sess
		other.ID, other.IdempotencyKey, other.CueID = uuid.New(), "k2", 2
		if _, _, err := env.Store.CreateExplainSession(bg, other, 1); !errors.Is(err, store.ErrExplainLimit) {
			t.Fatalf("limit: %v", err)
		}
	})
	t.Run("AddExplainFocus", func(t *testing.T) {
		eachFailure(t, env, func(st *store.Store) error {
			_, err := st.AddExplainFocus(bg, user, sess.ID, "zebras", answer, 2)
			return err
		})
		// Kept already: the session is returned as it is.
		eachFailure(t, env, func(st *store.Store) error {
			s, err := st.AddExplainFocus(bg, user, sess.ID, "zebras", json.RawMessage(`{"other":1}`), 2)
			if err == nil && string(s.FocusAnswers["zebras"]) != `{"a": 1}` {
				t.Errorf("kept answer %s", s.FocusAnswers["zebras"])
			}
			return err
		})
		testutil.Must(t, func() error { _, err := env.Store.AddExplainFocus(bg, user, sess.ID, "hello", answer, 2); return err }())
		if _, err := env.Store.AddExplainFocus(bg, user, sess.ID, "third", answer, 2); !errors.Is(err, store.ErrFocusLimit) {
			t.Fatalf("focus limit: %v", err)
		}
	})
	t.Run("AppendExplainFollowup", func(t *testing.T) {
		f := store.ExplainFollowup{Key: "f1", Question: "why?", Answer: answer, At: time.Now()}
		eachFailure(t, env, func(st *store.Store) error { _, err := st.AppendExplainFollowup(bg, user, sess.ID, f, 1); return err })
		eachFailure(t, env, func(st *store.Store) error {
			l, err := st.AppendExplainFollowup(bg, user, sess.ID, f, 1)
			if err == nil && len(l) != 1 {
				t.Errorf("followups %v", l)
			}
			return err
		})
		f.Key = "f2"
		if _, err := env.Store.AppendExplainFollowup(bg, user, sess.ID, f, 1); !errors.Is(err, store.ErrFollowupLimit) {
			t.Fatalf("followup limit: %v", err)
		}
		f.Answer = json.RawMessage(`{bad`)
		if _, err := env.Store.AppendExplainFollowup(bg, user, sess.ID, f, 5); err == nil {
			t.Fatal("invalid answer JSON stored")
		}
	})
	t.Run("ExplainCachedSentences", func(t *testing.T) {
		_, err := env.Store.PutExplainCache(bg, store.ExplainCached{ExplainKey: store.ExplainKey{VideoID: vid, CueID: 1, Lang: "vi", PromptVersion: "v"},
			Sentence: "Hello zebras.", Answer: answer, Model: "m"})
		testutil.Must(t, err)
		eachFailure(t, env, func(st *store.Store) error {
			m, err := st.ExplainCachedSentences(bg, vid, "vi", "v")
			if err == nil && m[1] != "Hello zebras." {
				t.Errorf("cached %v", m)
			}
			return err
		})
	})
}

func TestEventsStatementFailures(t *testing.T) {
	env := faultEnv(t)
	if n, err := env.Store.InsertEvents(bg, nil); n != 0 || err != nil {
		t.Fatalf("no events: %d %v", n, err)
	}
	env.Exec(`CREATE TABLE events_old_2000 PARTITION OF events FOR VALUES FROM ('2000-01-01') TO ('2000-02-01')`)
	env.Exec(`CREATE TABLE events_old_2001 PARTITION OF events FOR VALUES FROM ('2001-01-01') TO ('2001-02-01')`)
	cutoff := time.Date(2001, 3, 1, 0, 0, 0, 0, time.UTC)
	// A failing run may have dropped a partition before its failing statement: each run
	// puts them back first.
	eachFailure(t, env, func(st *store.Store) error {
		env.Exec(`CREATE TABLE IF NOT EXISTS events_old_2000 PARTITION OF events FOR VALUES FROM ('2000-01-01') TO ('2000-02-01')`)
		env.Exec(`CREATE TABLE IF NOT EXISTS events_old_2001 PARTITION OF events FOR VALUES FROM ('2001-01-01') TO ('2001-02-01')`)
		dropped, err := st.DropPartitionsBefore(bg, store.EventsTable, cutoff)
		if err == nil && len(dropped) != 2 {
			t.Errorf("dropped %v", dropped)
		}
		return err
	})
}

func TestIsPremium(t *testing.T) {
	env := faultEnv(t)
	u := premiumUser(t, env)
	if ok, err := env.Store.IsPremium(bg, u, time.Now()); !ok || err != nil {
		t.Fatalf("premium: %v %v", ok, err)
	}
	if ok, err := env.Store.IsPremium(bg, u, time.Now().AddDate(1, 0, 0)); ok || err != nil {
		t.Fatalf("after the period: %v %v", ok, err)
	}
	if _, err := env.Store.IsPremium(bg, uuid.New(), time.Now()); !errors.Is(err, store.ErrNotFound) {
		t.Fatalf("unknown user: %v", err)
	}
}
