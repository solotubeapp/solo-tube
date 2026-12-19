package store_test

import (
	"errors"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/testutil"
)

func TestCatalogStatementFailures(t *testing.T) {
	env := faultEnv(t)
	vid := testutil.VideoIDs[1]
	t.Run("PublishProcessed", func(t *testing.T) {
		tr, err := env.Store.GetTrack(bg, vid, "en")
		testutil.Must(t, err)
		emb := make([]float32, 768)
		emb[0] = 1
		a := store.VideoAnalysis{Level: 4, CEFR: "B1", WPM: 140, Features: map[string]any{"x": 1},
			Topics: map[int16]float32{1: 0.8, 2: 0.2}, Tags: map[string]float32{"zebras": 0.9}, Embedding: emb}
		eachFailure(t, env, func(st *store.Store) error { return st.PublishProcessed(bg, vid, []store.Track{tr}, a, "ready", "") })
		if err := env.Store.SaveAnalysis(bg, vid, store.VideoAnalysis{Features: map[string]any{"bad": make(chan int)}}); err == nil {
			t.Fatal("unencodable features saved")
		}
	})
	t.Run("SaveTranscript", func(t *testing.T) {
		eachFailure(t, env, func(st *store.Store) error {
			return st.SaveTranscript(bg, vid, "", "stt", "m", "en", []string{"w"}, []string{"s"})
		})
		if err := env.Store.SaveTranscript(bg, vid, "", "stt", "m", "en", make(chan int), nil); err == nil {
			t.Fatal("unencodable words saved")
		}
		if err := env.Store.SaveTranscript(bg, vid, "", "stt", "m", "en", nil, make(chan int)); err == nil {
			t.Fatal("unencodable segments saved")
		}
	})
}

func suggestion(t *testing.T, env *testutil.Env, ref, status string, by ...uuid.UUID) store.ChannelSuggestion {
	t.Helper()
	ch := "UC" + ref
	for len(ch) < 24 {
		ch += "0"
	}
	c, _, err := env.Store.SuggestChannel(bg, store.NewSuggestion{Ref: "id:" + ch, Input: ref, ChannelID: &ch, Title: ref,
		Status: status, SuggestedBy: append(by, newUser(t, env, false))[0]})
	testutil.Must(t, err)
	return c
}

func TestChannelVoteStatementFailures(t *testing.T) {
	env := faultEnv(t)
	week := store.VoteWeek(time.Now())
	voted := suggestion(t, env, "voted", "open")
	suggestion(t, env, "novotes", "open")
	user := newUser(t, env, false)
	t.Run("VoteChannel", func(t *testing.T) {
		eachFailure(t, env, func(st *store.Store) error { _, err := st.VoteChannel(bg, week, user, voted.ID, 3); return err })
		// Voting again reports the current state.
		eachFailure(t, env, func(st *store.Store) error {
			r, err := st.VoteChannel(bg, week, user, voted.ID, 3)
			if err == nil && (r.Votes != 1 || r.VotesLeft != 2) {
				t.Errorf("again: %+v", r)
			}
			return err
		})
	})
	t.Run("Board", func(t *testing.T) {
		eachFailure(t, env, func(st *store.Store) error {
			b, err := st.ChannelVoteBoard(bg, week, 10)
			if err == nil && (len(b.Candidates) != 2 || b.TotalVotes != 1) {
				t.Errorf("board %+v", b)
			}
			return err
		})
		eachFailure(t, env, func(st *store.Store) error {
			mine, used, err := st.MyChannelVotes(bg, week, user)
			if err == nil && (len(mine) != 1 || mine[0].Votes != 1 || used != 1) {
				t.Errorf("mine %+v used %d", mine, used)
			}
			return err
		})
	})
	t.Run("UnvoteChannel", func(t *testing.T) {
		eachFailure(t, env, func(st *store.Store) error { _, err := st.UnvoteChannel(bg, week, user, voted.ID, 3); return err })
	})
	t.Run("Suggestions", func(t *testing.T) {
		by := newUser(t, env, false)
		pending := suggestion(t, env, "pending", "pending_review", by)
		eachFailure(t, env, func(st *store.Store) error {
			l, err := st.MyChannelSuggestions(bg, by, 10)
			if err == nil && len(l) != 1 {
				t.Errorf("mine %+v", l)
			}
			return err
		})
		if err := env.Store.ApproveChannelSuggestion(bg, 1<<40, store.ResolvedChannel{ChannelID: "UCx"}); !errors.Is(err, store.ErrNotFound) {
			t.Fatalf("approve unknown: %v", err)
		}
		// Marking a suggestion that is not open: the current state is read for the message.
		eachFailure(t, env, func(st *store.Store) error {
			_, err := st.MarkChannelVoteWinner(bg, pending.ID, week)
			if errors.Is(err, store.ErrVoteClosed) {
				return nil
			}
			return err
		})
	})
}
