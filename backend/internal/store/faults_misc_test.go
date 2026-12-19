package store_test

import (
	"encoding/json"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/testutil"
)

func TestFeedAndClipStatementFailures(t *testing.T) {
	env := faultEnv(t)
	t.Run("RecomputeTrending", func(t *testing.T) {
		env.Exec(`INSERT INTO events (event_id, event_type, video_id, anon_id) VALUES ($1, 'play_start', $2, 'a1')`, uuid.New(), testutil.VideoIDs[0])
		eachFailure(t, env, func(st *store.Store) error { return st.RecomputeTrending(bg) })
		var n int
		testutil.Must(t, env.Pool.QueryRow(bg, `SELECT count(*) FROM trending_scores`).Scan(&n))
		if n != 1 {
			t.Fatalf("%d trending rows", n)
		}
	})
	t.Run("RecomputeClipPopularity", func(t *testing.T) {
		ids, err := env.Store.ReplaceClips(bg, testutil.VideoIDs[0], []store.ClipDraft{{StartSec: 0, EndSec: 4, FirstCue: 1, LastCue: 2, Title: "Hi", Quality: 0.8}}, "t")
		testutil.Must(t, err)
		env.Exec(`INSERT INTO events (event_id, event_type, anon_id, props) VALUES ($1, 'clip_save', 'a1', jsonb_build_object('clip_id', $2::text))`, uuid.New(), ids[0].String())
		eachFailure(t, env, func(st *store.Store) error { return st.RecomputeClipPopularity(bg) })
		var pop float32
		testutil.Must(t, env.Pool.QueryRow(bg, `SELECT popularity FROM clips WHERE id = $1`, ids[0]).Scan(&pop))
		if pop <= 0 {
			t.Fatalf("popularity %v", pop)
		}
		if cards, err := env.Store.ClipCardsByIDs(bg, uuid.New(), nil); err != nil || cards == nil || len(cards) != 0 {
			t.Fatalf("no ids: %v %v", cards, err)
		}
	})
	t.Run("RelatedIDs", func(t *testing.T) {
		u := newUser(t, env, false)
		// Two embedded neighbours are enough for a short list ...
		if ids, err := env.Store.RelatedIDs(bg, u, testutil.VideoIDs[0], 5.5, 2); err != nil || len(ids) != 2 {
			t.Fatalf("neighbours: %v %v", ids, err)
		}
		// ... a longer one is filled with same-topic videos.
		eachFailure(t, env, func(st *store.Store) error {
			_, err := st.RelatedIDs(bg, u, testutil.VideoIDs[0], 5.5, 10)
			return err
		})
	})
	t.Run("ContinueWatching", func(t *testing.T) {
		u := newUser(t, env, false)
		testutil.Must(t, env.Store.SaveProgress(bg, u, testutil.VideoIDs[1], 40, 40, false))
		eachFailure(t, env, func(st *store.Store) error {
			c, err := st.ContinueWatching(bg, u)
			if err == nil && (c == nil || c.ID != testutil.VideoIDs[1]) {
				t.Errorf("continue %+v", c)
			}
			return err
		})
	})
	t.Run("UpdateInterest moves an existing vector", func(t *testing.T) {
		u := newUser(t, env, false)
		testutil.Must(t, env.Store.UpdateInterest(bg, u, testutil.VideoIDs[0], 1)) // first video: copied
		testutil.Must(t, env.Store.UpdateInterest(bg, u, testutil.VideoIDs[1], 1)) // then averaged, at most half way
		var a, b float32
		testutil.Must(t, env.Pool.QueryRow(bg, `SELECT (interest::real[])[1], (interest::real[])[2] FROM users WHERE id = $1`, u).Scan(&a, &b))
		if a != 0.5 || b != 0.5 {
			t.Fatalf("interest %v %v", a, b)
		}
	})
}

func TestNotifyStatementFailures(t *testing.T) {
	env := faultEnv(t)
	now := time.Now()
	t.Run("SetPushToken moves a token", func(t *testing.T) {
		a, b := newUser(t, env, false), newUser(t, env, false)
		testutil.Must(t, env.Store.SetPushToken(bg, a, "dev-a", "ios", "tok-1"))
		eachFailure(t, env, func(st *store.Store) error { return st.SetPushToken(bg, b, "dev-b", "ios", "tok-1") })
		var owner uuid.UUID
		testutil.Must(t, env.Pool.QueryRow(bg, `SELECT user_id FROM user_devices WHERE push_token = 'tok-1'`).Scan(&owner))
		if owner != b {
			t.Fatal("token not moved")
		}
	})
	t.Run("no-op inputs and defaults", func(t *testing.T) {
		u := newUser(t, env, false)
		if n, err := env.Store.ClearPushTokens(bg, nil); n != 0 || err != nil {
			t.Fatal(n, err)
		}
		if n, err := env.Store.MarkRead(bg, u, nil, false); n != 0 || err != nil {
			t.Fatal(n, err)
		}
		if p, err := env.Store.GetNotificationPrefs(bg, u); err != nil || p != store.DefaultNotificationPrefs {
			t.Fatal(p, err)
		}
		if seq, err := env.Store.PushScheduleSeq(bg, u); seq != 0 || err != nil {
			t.Fatal(seq, err)
		}
	})
	t.Run("FanOutVideo pages", func(t *testing.T) {
		var users []uuid.UUID
		for range 3 {
			u := newUser(t, env, false)
			testutil.Must(t, env.Store.Follow(bg, u, testutil.ChannelID))
			users = append(users, u)
		}
		eachFailure(t, env, func(st *store.Store) error {
			env.Exec(`DELETE FROM notifications; DELETE FROM video_fanouts; DELETE FROM push_schedule`)
			n, err := st.FanOutVideo(bg, testutil.VideoIDs[0], now, now, 48*time.Hour, 2)
			if err == nil && n != 3 {
				t.Errorf("fanned out to %d", n)
			}
			return err
		})
		eachFailure(t, env, func(st *store.Store) error {
			pc, err := st.LoadPushContext(bg, users[0])
			if err == nil && len(pc.Pending) != 1 {
				t.Errorf("pending %+v", pc.Pending)
			}
			return err
		})
		eachFailure(t, env, func(st *store.Store) error {
			_, err := st.PruneNotifications(bg, now, time.Hour)
			return err
		})
	})
}

func TestPremiumStatementFailures(t *testing.T) {
	env := faultEnv(t)
	now := time.Now().UTC().Truncate(time.Second)
	exp := now.Add(30 * 24 * time.Hour)
	t.Run("upgrade of a guest's purchase made for another account", func(t *testing.T) {
		guest, claimer, hint := newUser(t, env, true), newUser(t, env, false), newUser(t, env, false)
		eachFailure(t, env, func(st *store.Store) error {
			env.Exec(`DELETE FROM subscriptions WHERE original_id IN ('up-1', 'up-2')`)
			env.Exec(`INSERT INTO subscriptions (platform, original_id, user_id, product_id, status, expires_at, state_at)
				VALUES ('google', 'up-1', $1, 'p', 'active', $2, $3)`, guest, exp, now.Add(-time.Hour))
			res, err := st.SaveSubscription(bg, store.Subscription{Platform: "google", OriginalID: "up-2", LinkedID: "up-1", ProductID: "p2",
				Status: store.SubActive, ExpiresAt: &exp, StateAt: now}, &claimer, &hint)
			if errors.Is(err, store.ErrPurchaseOwned) {
				if res.UserID == nil || *res.UserID != hint || res.PremiumUntil == nil {
					t.Errorf("linked to %v until %v", res.UserID, res.PremiumUntil)
				}
				return nil
			}
			return err
		})
		var gp *time.Time
		testutil.Must(t, env.Pool.QueryRow(bg, `SELECT premium_until FROM users WHERE id = $1`, guest).Scan(&gp))
		if gp != nil {
			t.Fatalf("the guest kept premium until %v", gp)
		}
	})
	t.Run("notification linked to the account it was bought for", func(t *testing.T) {
		hint := newUser(t, env, false)
		eachFailure(t, env, func(st *store.Store) error {
			env.Exec(`DELETE FROM subscriptions WHERE original_id = 'n-1'`)
			res, err := st.SaveSubscription(bg, store.Subscription{Platform: "apple", OriginalID: "n-1", ProductID: "p",
				Status: store.SubActive, ExpiresAt: &exp, StateAt: now}, nil, &hint)
			if err == nil && (res.UserID == nil || *res.UserID != hint) {
				t.Errorf("owner %v", res.UserID)
			}
			return err
		})
	})
	if until, err := env.Store.RecomputePremium(bg, uuid.New()); until != nil || err != nil {
		t.Fatalf("unknown user: %v %v", until, err)
	}
}

func TestProfileStatementFailures(t *testing.T) {
	env := faultEnv(t)
	t.Run("ChannelVocab recomputes", func(t *testing.T) {
		eachFailure(t, env, func(st *store.Store) error {
			env.Exec(`DELETE FROM channel_vocab`)
			_, err := st.ChannelVocab(bg, testutil.ChannelID)
			return err
		})
		env.Exec(`INSERT INTO channels (id, title) VALUES ('UCempty0000000000000000a', 'Empty')`)
		if w, err := env.Store.ChannelVocab(bg, "UCempty0000000000000000a"); err != nil || w == nil || len(w) != 0 {
			t.Fatalf("channel without videos: %v %v", w, err)
		}
	})
	t.Run("Meanings", func(t *testing.T) {
		env.Exec(`INSERT INTO dictionary_entries (lemma, lang, meaning, source) VALUES ('zebra', 'vi', 'ngựa vằn', 'curated')`)
		eachFailure(t, env, func(st *store.Store) error {
			m, err := st.Meanings(bg, "vi", []string{"zebra", "lion"})
			if err == nil && (len(m) != 1 || m["zebra"] != "ngựa vằn") {
				t.Errorf("meanings %v", m)
			}
			return err
		})
		if m, err := env.Store.Meanings(bg, "vi", nil); err != nil || m == nil || len(m) != 0 {
			t.Fatal(m, err)
		}
	})
	t.Run("RefreshLemmaDF", func(t *testing.T) {
		eachFailure(t, env, func(st *store.Store) error { return st.RefreshLemmaDF(bg) })
	})
	t.Run("backfills past the end keep their cursor", func(t *testing.T) {
		for _, job := range []string{store.VideoLemmasBackfill, store.VideoSearchBackfill} {
			env.Exec(`INSERT INTO maintenance_jobs (job) VALUES ($1) ON CONFLICT (job) DO NOTHING`, job)
			env.Exec(`UPDATE maintenance_jobs SET cursor = 'zzzz', done_at = NULL WHERE job = $1`, job)
		}
		if n, done, err := env.Store.BackfillVideoLemmas(bg, 10); n != 0 || !done || err != nil {
			t.Fatal(n, done, err)
		}
		if n, done, err := env.Store.BackfillVideoSearch(bg, 10); n != 0 || !done || err != nil {
			t.Fatal(n, done, err)
		}
		var cursors string
		testutil.Must(t, env.Pool.QueryRow(bg, `SELECT string_agg(cursor || ':' || (done_at IS NOT NULL)::text, ',' ORDER BY job) FROM maintenance_jobs
			WHERE job IN ($1, $2)`, store.VideoLemmasBackfill, store.VideoSearchBackfill).Scan(&cursors))
		if cursors != "zzzz:true,zzzz:true" {
			t.Fatalf("jobs %s", cursors)
		}
		env.Exec(`UPDATE maintenance_jobs SET cursor = '', done_at = NULL WHERE job = $1`, store.VideoSearchBackfill)
		eachFailure(t, env, func(st *store.Store) error {
			_, _, err := st.BackfillVideoSearch(bg, 100)
			return err
		})
	})
	u := newUser(t, env, false)
	testutil.Must(t, env.Store.AddWatchTime(bg, u, time.Now(), 0))
	testutil.Must(t, env.Store.AddWatchTime(bg, u, time.Now(), -5))
	var n int
	testutil.Must(t, env.Pool.QueryRow(bg, `SELECT count(*) FROM watch_days WHERE user_id = $1`, u).Scan(&n))
	if n != 0 {
		t.Fatal("no time watched still wrote a day")
	}
}

func TestPartitionIndexStatementFailures(t *testing.T) {
	env := faultEnv(t)
	testutil.Must(t, env.Store.BuildPartitionIndexes(bg, nil)) // the migrations' own ON ONLY indexes
	var parts []string
	rows, err := env.Pool.Query(bg, `SELECT c.relname FROM pg_inherits h JOIN pg_class c ON c.oid = h.inhrelid
		WHERE h.inhparent = 'events'::regclass ORDER BY 1`)
	testutil.Must(t, err)
	for rows.Next() {
		var p string
		testutil.Must(t, rows.Scan(&p))
		parts = append(parts, p)
	}
	testutil.Must(t, rows.Err())
	if len(parts) == 0 {
		t.Fatal("events has no partitions")
	}
	// A unique index ON ONLY the parent, and the copy of the first partition left
	// INVALID by an interrupted build.
	stale := parts[0] + "_test_uniq"
	eachFailure(t, env, func(st *store.Store) error {
		env.Exec(`DROP INDEX IF EXISTS events_test_uniq`)
		env.Exec(`DROP INDEX IF EXISTS ` + stale)
		env.Exec(`CREATE UNIQUE INDEX events_test_uniq ON ONLY events (event_id, server_ts)`)
		env.Exec(`CREATE INDEX ` + stale + ` ON ` + parts[0] + ` (event_id)`)
		env.Exec(`UPDATE pg_index SET indisvalid = false WHERE indexrelid = '` + stale + `'::regclass`)
		var built []store.PartitionIndex
		err := st.BuildPartitionIndexes(bg, func(ix store.PartitionIndex) { built = append(built, ix) })
		if err == nil && (len(built) != len(parts) || built[0].Index != stale) {
			t.Errorf("built %+v", built)
		}
		return err
	})
	var def string
	testutil.Must(t, env.Pool.QueryRow(bg, `SELECT i.indisvalid::text || ' ' || pg_get_indexdef(i.indexrelid) FROM pg_index i
		WHERE i.indexrelid = '`+stale+`'::regclass`).Scan(&def))
	if !strings.HasPrefix(def, "true CREATE UNIQUE INDEX "+stale) || !strings.HasSuffix(def, "(event_id, server_ts)") {
		t.Fatalf("rebuilt copy: %s", def)
	}
}

func TestReadStatementFailures(t *testing.T) {
	env := faultEnv(t)
	t.Run("Stats", func(t *testing.T) {
		u := newUser(t, env, false)
		now := time.Now().UTC()
		_, err := env.Store.SaveWord(bg, u, store.WordInput{Lemma: "zebra", Lang: "vi", Word: "zebra", Entry: json.RawMessage(`{}`), SavedAt: now}, 0)
		testutil.Must(t, err)
		_, err = env.Store.ApplyReviews(bg, u, []store.Review{{ID: uuid.New(), Lemma: "zebra", Rating: 3, ReviewedAt: now,
			Card: store.Card{State: store.CardReview, Stability: ptr(2.0), Difficulty: ptr(5.0), Due: now.Add(48 * time.Hour)}}})
		testutil.Must(t, err)
		day := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, time.UTC)
		eachFailure(t, env, func(st *store.Store) error {
			s, err := st.Stats(bg, u, day.AddDate(0, 0, -1), day, 0)
			if err == nil && (s.Reviews != 1 || s.WordsSaved != 1 || s.Days[1].Saved != 1) {
				t.Errorf("stats %+v", s)
			}
			return err
		})
	})
	t.Run("PublicVideoDetail", func(t *testing.T) {
		eachFailure(t, env, func(st *store.Store) error {
			_, err := st.PublicVideoDetail(bg, testutil.VideoIDs[0])
			return err
		})
	})
	t.Run("ReportVideoUnavailable", func(t *testing.T) {
		u := newUser(t, env, false)
		eachFailure(t, env, func(st *store.Store) error {
			_, err := st.ReportVideoUnavailable(bg, u, testutil.VideoIDs[2], "removed")
			return err
		})
	})
	t.Run("seasonal defaults", func(t *testing.T) {
		env.Exec(`DELETE FROM seasonal_config`)
		if c, err := env.Store.GetSeasonalConfig(bg); err != nil || !c.Enabled || !c.EffectsEnabled {
			t.Fatal(c, err)
		}
		for _, limit := range []int{0, 5} {
			slugs := []string{"christmas"}
			if limit > 0 {
				slugs = nil
			}
			if ids, err := env.Store.TaggedReadyVideoIDs(bg, slugs, nil, limit); err != nil || ids == nil || len(ids) != 0 {
				t.Fatal(ids, err)
			}
		}
	})
}

func TestSearchQueryBuilding(t *testing.T) {
	long := strings.Repeat("á", 45)
	if w := store.QueryWords("Go " + long); len(w) != 2 || w[1] != strings.Repeat("á", 40) {
		t.Fatalf("words %q", w)
	}
	// Weights apply to every word; only the last (when long enough) is a prefix.
	if q := store.BuildTSQuery("big cat", store.MatchAll, "A"); q != "big:A & cat:*A" {
		t.Fatalf("query %q", q)
	}
	if q := store.BuildTSQuery("cat x", store.MatchAny, "AB"); q != "cat:AB | x:AB" {
		t.Fatalf("query %q", q)
	}
	env := faultEnv(t)
	if c, err := env.Store.SearchChannels(bg, uuid.New(), "", nil, "", 10); err != nil || c == nil || len(c) != 0 {
		t.Fatal(c, err)
	}
	if s, err := env.Store.Suggest(bg, "", 10); err != nil || s == nil || len(s) != 0 {
		t.Fatal(s, err)
	}
}
