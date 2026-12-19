package feed

import (
	"fmt"
	"math/rand/v2"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

var now = time.Date(2026, 12, 18, 0, 0, 0, 0, time.UTC)

func TestScorePrefersLevelAndTopic(t *testing.T) {
	base := store.Candidate{Level: 5.3, TopicScore: 1, Popularity: 0.5, PublishedAt: now.AddDate(0, 0, -3)}
	good, _ := Score(base, 5, now)
	tooHard := base
	tooHard.Level = 9
	offTopic := base
	offTopic.TopicScore = 0
	if s, _ := Score(tooHard, 5, now); s >= good {
		t.Errorf("too-hard video scored %v >= %v", s, good)
	}
	if s, _ := Score(offTopic, 5, now); s >= good {
		t.Errorf("off-topic video scored %v >= %v", s, good)
	}
}

func cands(n, channels int) []store.Candidate {
	out := make([]store.Candidate, n)
	for i := range out {
		out[i] = store.Candidate{
			VideoID: fmt.Sprintf("v%03d", i), ChannelID: fmt.Sprintf("c%d", i%channels),
			Level: 5, TopicScore: 1 - float32(i)/float32(n), PublishedAt: now,
		}
	}
	return out
}

func TestRankDiversifiesChannels(t *testing.T) {
	// The top 20 all come from one channel; the rest from others.
	c := cands(60, 6)
	for i := 0; i < 20; i++ {
		c[i].ChannelID = "same"
	}
	out := Rank(c, 5, now, rand.New(rand.NewPCG(1, 2)))
	if len(out) != len(c) {
		t.Fatalf("lost candidates: %d of %d", len(out), len(c))
	}
	run := 1
	for i := 1; i < 30; i++ {
		if out[i].ChannelID == out[i-1].ChannelID {
			run++
		} else {
			run = 1
		}
		if run > 2 {
			t.Fatalf("channel %s appears %d times in a row at %d", out[i].ChannelID, run, i)
		}
	}
}

func TestRankAddsExploration(t *testing.T) {
	c := cands(40, 8)
	for i := 30; i < 40; i++ {
		c[i].TopicScore = 0 // off-topic
	}
	out := Rank(c, 5, now, rand.New(rand.NewPCG(3, 4)))
	explore := 0
	for _, s := range out[:20] {
		if s.Explore {
			explore++
		}
	}
	if explore < 1 || explore > 3 {
		t.Fatalf("expected about 1 exploration slot per 10 in the first 20, got %d", explore)
	}
	seen := map[string]bool{}
	for _, s := range out {
		if seen[s.VideoID] {
			t.Fatalf("duplicate %s", s.VideoID)
		}
		seen[s.VideoID] = true
	}
}
