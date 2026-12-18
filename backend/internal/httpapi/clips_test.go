package httpapi

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/hibiken/asynq"

	"github.com/solotubeapp/solo-tube/backend/internal/config"
	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/pipeline"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// clipTrack is 24 cues of 5 s (0-120 s); every third cue ends a sentence.
func clipTrack() json.RawMessage {
	var cues []map[string]any
	for i := 1; i <= 24; i++ {
		t := "and the story goes on"
		switch i % 3 {
		case 1:
			t = "Then something happened"
		case 0:
			t = "and that was the end."
		}
		cues = append(cues, map[string]any{"i": i, "s": float64(i-1) * 5, "e": float64(i) * 5, "t": t})
	}
	b, _ := json.Marshal(cues)
	return b
}

// fakeClipLLM is a Gemini endpoint whose answer the test can change between runs.
func fakeClipLLM(t *testing.T, answer *string) llm.Client {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.Copy(io.Discard, r.Body)
		_ = json.NewEncoder(w).Encode(map[string]any{
			"candidates":   []any{map[string]any{"content": map[string]any{"parts": []any{map[string]any{"text": *answer}}}}},
			"modelVersion": "fake-clips",
		})
	}))
	t.Cleanup(srv.Close)
	g := llm.NewGemini("test")
	g.BaseURL, g.MaxRetries = srv.URL, 0
	return g
}

func TestClipsPipelineStep(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	score := float32(1)
	must(t, e.st.SaveTrack(ctx, store.Track{VideoID: "vid00000001", Lang: "en", Kind: "original", Source: "stt", ModelVersion: "t",
		Cues: clipTrack(), CueCount: 24, QAScore: &score, Status: "published"}))
	answer := `{"clips":[{"first":1,"last":6,"title":"First moment","score":0.9},
		{"first":7,"last":12,"title":"Second moment","score":0.8},
		{"first":5,"last":7,"title":"invalid: mid-sentence and short","score":0.95}]}`
	p := &pipeline.Pipeline{Cfg: config.Config{ClassifyModel: "fake"}, Store: e.st, LLM: fakeClipLLM(t, &answer),
		Log: slog.New(slog.NewTextHandler(tlog{t}, nil))}

	must(t, p.ProcessClips(ctx, "vid00000001"))
	clips, err := e.st.ClipsForVideo(ctx, uuid.Nil, "vid00000001")
	must(t, err)
	if len(clips) != 2 || clips[0].Title != "First moment" || clips[0].StartSec != 0 || clips[0].EndSec != 30 ||
		clips[1].FirstCue != 7 || clips[1].LastCue != 12 || clips[0].Level != 5 {
		t.Fatalf("clips after first run: %+v", clips)
	}
	first, second := clips[0].ID, clips[1].ID

	// A learner saves the second clip; a re-run keeps the first range (same id), drops
	// the second (hidden, still in the saved list) and adds a new one.
	user, err := e.st.UpsertUser(ctx, store.Identity{FirebaseUID: "dev:saver"})
	must(t, err)
	must(t, e.st.SaveClip(ctx, user, second))
	answer = `{"clips":[{"first":1,"last":6,"title":"First moment, renamed","score":0.7},{"first":13,"last":21,"title":"Third","score":0.6}]}`
	must(t, p.ProcessClips(ctx, "vid00000001"))
	clips, err = e.st.ClipsForVideo(ctx, uuid.Nil, "vid00000001")
	must(t, err)
	if len(clips) != 2 || clips[0].ID != first || clips[0].Title != "First moment, renamed" || clips[1].FirstCue != 13 {
		t.Fatalf("clips after re-run: %+v", clips)
	}
	saved, err := e.st.SavedClips(ctx, user, time.Time{}, uuid.Nil, 10)
	must(t, err)
	if len(saved) != 1 || saved[0].ID != second || !saved[0].Saved {
		t.Fatalf("saved clip lost after re-run: %+v", saved)
	}

	// An LLM error fails the step (retried by the queue) and keeps the current clips.
	answer = `garbage`
	if err := p.ProcessClips(ctx, "vid00000001"); err == nil {
		t.Fatal("bad model output accepted")
	}
	if c, _ := e.st.ClipsForVideo(ctx, uuid.Nil, "vid00000001"); len(c) != 2 {
		t.Fatalf("clips changed after a failed run: %d", len(c))
	}
	// Unpublished subtitles: nothing to do. Unknown video: not retried.
	must(t, e.st.SetTrackStatus(ctx, "vid00000002", "en", "needs_review"))
	if err := p.ProcessClips(ctx, "vid00000002"); err != nil {
		t.Fatalf("unpublished track: %v", err)
	}
	if err := p.ProcessClips(ctx, "zzzzzzzzzzz"); !errors.Is(err, asynq.SkipRetry) {
		t.Fatalf("missing track: %v, want SkipRetry", err)
	}
}

type clipItem struct {
	ID        string     `json:"id"`
	VideoID   string     `json:"video_id"`
	StartSec  float64    `json:"start_sec"`
	EndSec    float64    `json:"end_sec"`
	FirstCue  int        `json:"first_cue"`
	LastCue   int        `json:"last_cue"`
	Title     string     `json:"title"`
	CEFR      string     `json:"cefr"`
	Following bool       `json:"following"`
	Saved     bool       `json:"saved"`
	SavedAt   *time.Time `json:"saved_at"`
	Video     struct {
		ID          string `json:"id"`
		DurationSec int    `json:"duration_sec"`
		Channel     struct {
			ID    string `json:"id"`
			Title string `json:"title"`
		} `json:"channel"`
	} `json:"video"`
}

type clipPageOut struct {
	Items      []clipItem `json:"items"`
	NextCursor string     `json:"next_cursor"`
	RequestID  string     `json:"request_id"`
}

// seedClips gives each seeded video five 25 s clips (15 in all).
func seedClips(t *testing.T, st *store.Store) {
	ctx := context.Background()
	for _, v := range []string{"vid00000001", "vid00000002", "vid00000003"} {
		var drafts []store.ClipDraft
		for i := 0; i < 5; i++ {
			s := float32(i * 40)
			drafts = append(drafts, store.ClipDraft{StartSec: s, EndSec: s + 25, FirstCue: i*10 + 1, LastCue: i*10 + 5,
				Title: fmt.Sprintf("%s clip %d", v, i), Quality: 0.9 - float32(i)/10})
		}
		_, err := st.ReplaceClips(ctx, v, drafts, "test")
		must(t, err)
	}
}

// pages walks a clip feed to the end and returns every item.
func (e *env) pages(path, token string, wantPages int) []clipItem {
	e.t.Helper()
	var all []clipItem
	cursor := ""
	for n := 0; ; n++ {
		var p clipPageOut
		q := path
		if cursor != "" {
			q += "?cursor=" + cursor
		}
		if code := e.do("GET", q, token, nil, &p); code != 200 {
			e.t.Fatalf("GET %s: %d", q, code)
		}
		all = append(all, p.Items...)
		if p.NextCursor == "" {
			if n+1 != wantPages {
				e.t.Fatalf("%s: %d pages, want %d", path, n+1, wantPages)
			}
			return all
		}
		if len(p.Items) != clipPageSize {
			e.t.Fatalf("%s: short page %d before the end", path, len(p.Items))
		}
		cursor = p.NextCursor
	}
}

func uniqueIDs(t *testing.T, items []clipItem) map[string]clipItem {
	t.Helper()
	m := map[string]clipItem{}
	for _, it := range items {
		if _, dup := m[it.ID]; dup {
			t.Fatalf("clip %s served twice", it.ID)
		}
		m[it.ID] = it
	}
	return m
}

func TestClipFeedAPI(t *testing.T) {
	e := setup(t)
	seedClips(t, e.st)
	const alice = "dev:alice"
	if code := e.do("GET", "/v1/clips/feed/for_you", "", nil, nil); code != 401 {
		t.Fatalf("no token: %d", code)
	}
	e.do("PATCH", "/v1/me", alice, map[string]any{"level": 5, "topics": []int{2, 3, 9}, "onboarded": true}, nil)

	// For You: every clip once, 10 per page, never the same video twice in a row while
	// another video is left.
	all := e.pages("/v1/clips/feed/for_you", alice, 2)
	byID := uniqueIDs(t, all)
	if len(byID) != 15 {
		t.Fatalf("for you served %d clips, want 15", len(byID))
	}
	for i := 1; i < len(all); i++ {
		if all[i].VideoID == all[i-1].VideoID {
			for _, rest := range all[i:] {
				if rest.VideoID != all[i].VideoID {
					t.Fatalf("video %s twice in a row at %d while others remain", all[i].VideoID, i)
				}
			}
		}
	}
	c0 := all[0]
	if c0.Video.Channel.Title != "Test Channel" || c0.Video.ID != c0.VideoID || c0.EndSec-c0.StartSec != 25 ||
		c0.CEFR != "B1" || c0.Following || c0.Saved || c0.Title == "" {
		t.Fatalf("clip card: %+v", c0)
	}
	if code := e.do("GET", "/v1/clips/feed/for_you?cursor=junk", alice, nil, nil); code != 400 {
		t.Fatalf("bad cursor: %d", code)
	}
	if code := e.do("GET", "/v1/clips/feed/trending", alice, nil, nil); code != 404 {
		t.Fatalf("unknown tab: %d", code)
	}

	// Following: empty until the learner follows the channel, then keyset pages.
	var p clipPageOut
	if code := e.do("GET", "/v1/clips/feed/following", alice, nil, &p); code != 200 || len(p.Items) != 0 || p.NextCursor != "" {
		t.Fatalf("following before follow: %d %+v", code, p)
	}
	e.do("PUT", "/v1/channels/UCtest00000000000000000a/follow", alice, nil, nil)
	fol := e.pages("/v1/clips/feed/following", alice, 2)
	if len(uniqueIDs(t, fol)) != 15 || !fol[0].Following {
		t.Fatalf("following: %d clips, first %+v", len(fol), fol[0])
	}
	// Newest video first, each video's clips in playback order.
	for i, it := range fol {
		wantVideo := []string{"vid00000001", "vid00000002", "vid00000003"}[i/5]
		if it.VideoID != wantVideo || it.StartSec != float64((i%5)*40) {
			t.Fatalf("following order at %d: %s %v", i, it.VideoID, it.StartSec)
		}
	}
	if code := e.do("GET", "/v1/clips/feed/following?cursor=1_x_", alice, nil, nil); code != 400 {
		t.Fatalf("bad following cursor: %d", code)
	}

	// Save: idempotent, visible on cards and in the saved list; unsave removes it.
	path := "/v1/clips/" + c0.ID + "/save"
	for i := 0; i < 2; i++ {
		if code := e.do("PUT", path, alice, nil, nil); code != 204 {
			t.Fatalf("save #%d: %d", i, code)
		}
	}
	if code := e.do("PUT", "/v1/clips/not-a-uuid/save", alice, nil, nil); code != 400 {
		t.Fatalf("bad clip id: %d", code)
	}
	if code := e.do("PUT", "/v1/clips/"+uuid.NewString()+"/save", alice, nil, nil); code != 404 {
		t.Fatalf("unknown clip: %d", code)
	}
	var saved clipPageOut
	if code := e.do("GET", "/v1/clips/saved", alice, nil, &saved); code != 200 || len(saved.Items) != 1 ||
		saved.Items[0].ID != c0.ID || !saved.Items[0].Saved || saved.Items[0].SavedAt == nil {
		t.Fatalf("saved list: %d %+v", code, saved)
	}
	if code := e.do("GET", "/v1/clips/saved", "dev:bob", nil, &saved); code != 200 || len(saved.Items) != 0 {
		t.Fatalf("saved list leaked to another user: %+v", saved)
	}
	var vc struct {
		Items []clipItem `json:"items"`
	}
	if code := e.do("GET", "/v1/videos/"+c0.VideoID+"/clips", alice, nil, &vc); code != 200 || len(vc.Items) != 5 {
		t.Fatalf("video clips: %d %+v", code, vc)
	}
	for i, it := range vc.Items {
		if i > 0 && it.StartSec <= vc.Items[i-1].StartSec {
			t.Fatalf("video clips out of order: %+v", vc.Items)
		}
		if it.ID == c0.ID && !it.Saved {
			t.Fatal("saved flag missing on the card")
		}
	}
	if code := e.do("DELETE", path, alice, nil, nil); code != 204 {
		t.Fatalf("unsave: %d", code)
	}
	if code := e.do("DELETE", path, alice, nil, nil); code != 204 {
		t.Fatalf("unsave twice: %d", code)
	}
	e.do("GET", "/v1/clips/saved", alice, nil, &saved)
	if len(saved.Items) != 0 {
		t.Fatalf("unsave kept the clip: %+v", saved)
	}

	// A clip the learner just viewed goes to the end of the next For You list.
	ev := map[string]any{"batch_id": uuid.NewString(), "events": []map[string]any{{
		"event_id": uuid.NewString(), "type": "clip_view", "video_id": c0.VideoID, "props": map[string]string{"clip_id": c0.ID}}}}
	var acc map[string]int
	if code := e.do("POST", "/v1/events", alice, ev, &acc); code != 200 || acc["accepted"] != 1 {
		t.Fatalf("clip event: %d %v", code, acc)
	}
	again := e.pages("/v1/clips/feed/for_you", alice, 2)
	if again[len(again)-1].ID != c0.ID || len(uniqueIDs(t, again)) != 15 {
		t.Fatalf("seen clip %s not last: %+v", c0.ID, again)
	}
}

func TestClipPopularityMergeAndExport(t *testing.T) {
	e := setup(t)
	seedClips(t, e.st)
	ctx := context.Background()
	clips, err := e.st.ClipsForVideo(ctx, uuid.Nil, "vid00000002")
	must(t, err)
	hot := clips[2]

	// Ten learners view the clip, eight finish it, three save it, one skips another one.
	var evs []store.Event
	for i := 0; i < 10; i++ {
		u, err := e.st.UpsertUser(ctx, store.Identity{FirebaseUID: fmt.Sprintf("dev:viewer%d", i)})
		must(t, err)
		add := func(typ string, clip uuid.UUID) {
			vid := "vid00000002"
			evs = append(evs, store.Event{EventID: uuid.New(), UserID: &u, EventType: typ, VideoID: &vid,
				Props: json.RawMessage(`{"clip_id":"` + clip.String() + `"}`)})
		}
		add("clip_view", hot.ID)
		if i < 8 {
			add("clip_complete", hot.ID)
		}
		if i < 3 {
			add("clip_save", hot.ID)
		}
		if i == 0 {
			add("clip_view", clips[0].ID)
			add("clip_skip", clips[0].ID)
		}
	}
	// Junk props must not break the job.
	vid := "vid00000002"
	evs = append(evs, store.Event{EventID: uuid.New(), EventType: "clip_view", VideoID: &vid, AnonID: "a", Props: json.RawMessage(`{"clip_id":"nope"}`)})
	_, err = e.st.InsertEvents(ctx, evs)
	must(t, err)
	must(t, e.st.RecomputeClipPopularity(ctx))
	exp, err := e.st.ExportClips(ctx)
	must(t, err)
	if len(exp) != 15 {
		t.Fatalf("export: %d clips, want 15", len(exp))
	}
	var hotPop, skippedPop float32 = -1, -1
	for _, c := range exp {
		if c.Video.Channel.Title == "" || c.TopicWeights[2] != 1 || c.Following || c.Saved {
			t.Fatalf("export row: %+v", c)
		}
		switch c.ID {
		case hot.ID:
			hotPop = c.Popularity
		case clips[0].ID:
			skippedPop = c.Popularity
		}
	}
	// (8 + 2*3) / (10 + 10) = 0.7, blended 0.6 with the video's popularity (0).
	if hotPop < 0.41 || hotPop > 0.43 || skippedPop != 0 {
		t.Fatalf("popularity: hot %v, skipped %v", hotPop, skippedPop)
	}

	// A guest's saved clips move into the account they sign in to.
	const guest = "dev:anon-clips"
	if code := e.do("PUT", "/v1/clips/"+hot.ID.String()+"/save", guest, nil, nil); code != 204 {
		t.Fatalf("guest save: %d", code)
	}
	if code := e.do("POST", "/v1/me/merge", "dev:carol", map[string]any{"guest_token": guest}, nil); code != 204 && code != 200 {
		t.Fatalf("merge: %d", code)
	}
	var saved clipPageOut
	if e.do("GET", "/v1/clips/saved", "dev:carol", nil, &saved); len(saved.Items) != 1 || saved.Items[0].ID != hot.ID.String() {
		t.Fatalf("merged saved clips: %+v", saved)
	}
}

func TestSavedClipsPaging(t *testing.T) {
	e := setup(t)
	seedClips(t, e.st)
	ctx := context.Background()
	const dana = "dev:dana"
	for _, v := range []string{"vid00000001", "vid00000002", "vid00000003"} {
		clips, err := e.st.ClipsForVideo(ctx, uuid.Nil, v)
		must(t, err)
		for _, c := range clips {
			if code := e.do("PUT", "/v1/clips/"+c.ID.String()+"/save", dana, nil, nil); code != 204 {
				t.Fatalf("save: %d", code)
			}
		}
	}
	// 15 saved clips fit one API page (20); the keyset is checked through the store.
	all := e.pages("/v1/clips/saved", dana, 1)
	if len(uniqueIDs(t, all)) != 15 {
		t.Fatalf("saved: %d", len(all))
	}
	u, err := e.st.UpsertUser(ctx, store.Identity{FirebaseUID: dana})
	must(t, err)
	first, err := e.st.SavedClips(ctx, u, time.Time{}, uuid.Nil, 6)
	must(t, err)
	last := first[len(first)-1]
	rest, err := e.st.SavedClips(ctx, u, *last.SavedAt, last.ID, 100)
	must(t, err)
	if len(first) != 6 || len(rest) != 9 {
		t.Fatalf("keyset pages: %d + %d", len(first), len(rest))
	}
	seen := map[uuid.UUID]bool{}
	for _, c := range append(first, rest...) {
		if seen[c.ID] {
			t.Fatalf("clip %s on two pages", c.ID)
		}
		seen[c.ID] = true
	}
	if !strings.HasPrefix(all[0].Title, "vid00000003") {
		t.Fatalf("saved list not newest first: %s", all[0].Title)
	}
}
