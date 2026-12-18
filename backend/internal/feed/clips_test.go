package feed

import (
	"fmt"
	"math/rand/v2"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

func clipCand(video, channel string, quality float32) store.ClipCandidate {
	return store.ClipCandidate{
		ClipID: uuid.New(), VideoID: video, ChannelID: channel, Level: 5.3, Quality: quality,
		TopicScore: 1, Popularity: 0.3, PublishedAt: now.AddDate(0, 0, -2),
	}
}

func TestClipScore(t *testing.T) {
	base := clipCand("v1", "c1", 0.8)
	good, parts := ClipScore(base, 5, now)
	if _, ok := parts["sim"]; ok {
		t.Error("clips have no similarity feature")
	}
	if good <= 0 || good > 1.01 {
		t.Errorf("score %v outside 0..1", good)
	}
	worse := base
	worse.Quality = 0.2
	seen := base
	seen.Seen = true
	hard := base
	hard.Level = 9.5
	followed := base
	followed.Followed = true
	for name, c := range map[string]store.ClipCandidate{"low quality": worse, "seen": seen, "too hard": hard} {
		if s, _ := ClipScore(c, 5, now); s >= good {
			t.Errorf("%s clip scored %v >= %v", name, s, good)
		}
	}
	if s, _ := ClipScore(followed, 5, now); s <= good {
		t.Errorf("followed channel did not help: %v <= %v", s, good)
	}
	// A seen clip ranks below every unseen one, even a mediocre one.
	mediocre := base
	mediocre.Quality, mediocre.TopicScore, mediocre.Level = 0, 0, 7
	ms, _ := ClipScore(mediocre, 5, now)
	if ss, _ := ClipScore(seen, 5, now); ss >= ms {
		t.Errorf("seen clip %v outranks an unseen mediocre one %v", ss, ms)
	}
}

func TestRankClipsSpreadsVideosAndChannels(t *testing.T) {
	// Video A's five clips are the best; B and C (same channel) follow; D another channel.
	var c []store.ClipCandidate
	for i := 0; i < 5; i++ {
		c = append(c, clipCand("A", "ch1", 0.99-float32(i)*0.01))
	}
	for i := 0; i < 3; i++ {
		c = append(c, clipCand("B", "ch2", 0.5), clipCand("C", "ch2", 0.5), clipCand("D", "ch3", 0.4))
	}
	out := RankClips(c, 5, now, rand.New(rand.NewPCG(1, 2)))
	if len(out) != len(c) {
		t.Fatalf("lost clips: %d of %d", len(out), len(c))
	}
	if out[0].VideoID != "A" {
		t.Fatalf("best clip not first: %+v", out[0])
	}
	for i := 1; i < len(out); i++ {
		// Only once every other video is used up may the same video repeat.
		if out[i].VideoID == out[i-1].VideoID {
			for _, rest := range out[i:] {
				if rest.VideoID != out[i].VideoID {
					t.Fatalf("video %s twice in a row at %d while others remain", out[i].VideoID, i)
				}
			}
		}
		if i >= 2 && out[i].ChannelID == out[i-1].ChannelID && out[i].ChannelID == out[i-2].ChannelID {
			for _, rest := range out[i:] {
				if rest.ChannelID != out[i].ChannelID && rest.VideoID != out[i-1].VideoID {
					t.Fatalf("channel %s three times in a row at %d while others remain", out[i].ChannelID, i)
				}
			}
		}
	}
}

func TestRankClipsSingleVideo(t *testing.T) {
	var c []store.ClipCandidate
	for i := 0; i < 4; i++ {
		c = append(c, clipCand("only", "ch", float32(i)/4))
	}
	out := RankClips(c, 5, now, rand.New(rand.NewPCG(3, 4)))
	if len(out) != 4 || out[0].Quality != 0.75 {
		t.Fatalf("single-video catalog: %+v", out)
	}
}

func TestKeysetCursor(t *testing.T) {
	ts := time.Date(2026, 12, 1, 10, 30, 0, 123456000, time.UTC)
	id := uuid.New()
	gotTS, gotID, err := parseKeyset(KeysetCursor(ts, id))
	if err != nil || !gotTS.Equal(ts) || gotID != id {
		t.Fatalf("round trip: %v %v %v", gotTS, gotID, err)
	}
	if ts, id, err := parseKeyset(""); err != nil || !ts.IsZero() || id != uuid.Nil {
		t.Fatal("empty cursor must mean first page")
	}
	for _, bad := range []string{"x", "123", "abc_" + id.String(), "123_notauuid", "-5_" + id.String(), fmt.Sprint(int64(1) << 62)} {
		if _, _, err := parseKeyset(bad); err != ErrBadCursor {
			t.Errorf("parseKeyset(%q) = %v, want ErrBadCursor", bad, err)
		}
	}
	k := store.ClipKey{PublishedAt: ts, VideoID: "a_b-c_d1234", StartSec: 12.34}
	if got, err := parseClipKey(ClipKeyCursor(k)); err != nil || !got.PublishedAt.Equal(ts) || got.VideoID != k.VideoID || got.StartSec != k.StartSec {
		t.Fatalf("clip key round trip: %+v %v", got, err)
	}
	for _, bad := range []string{"1_2", "x_1_vid", "1_x_vid", "1_-3_vid", "1_2_"} {
		if _, err := parseClipKey(bad); err != ErrBadCursor {
			t.Errorf("parseClipKey(%q) = %v, want ErrBadCursor", bad, err)
		}
	}
	if _, _, err := parseListCursor("nope"); err != ErrBadCursor {
		t.Error("bad list cursor accepted")
	}
}

func TestRankClipsOneChannelStillSpreadsVideos(t *testing.T) {
	var c []store.ClipCandidate
	for i := 0; i < 4; i++ {
		c = append(c, clipCand("A", "ch", 0.9), clipCand("B", "ch", 0.5))
	}
	out := RankClips(c, 5, now, rand.New(rand.NewPCG(5, 6)))
	for i := 1; i < len(out); i++ {
		if out[i].VideoID == out[i-1].VideoID {
			t.Fatalf("video %s twice in a row at %d", out[i].VideoID, i)
		}
	}
}

func TestRankClipsSeenLast(t *testing.T) {
	a, b := clipCand("A", "ch1", 0.9), clipCand("B", "ch2", 0.1)
	a.Seen = true
	a2 := clipCand("A", "ch1", 0.2)
	out := RankClips([]store.ClipCandidate{a, b, a2}, 5, now, rand.New(rand.NewPCG(7, 8)))
	if out[2].ClipID != a.ClipID {
		t.Fatalf("seen clip not last: %+v", out)
	}
}
