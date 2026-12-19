package batch

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/segment"
	"github.com/solotubeapp/solo-tube/backend/internal/stt"
	"github.com/solotubeapp/solo-tube/backend/internal/translate"
	"github.com/solotubeapp/solo-tube/backend/internal/youtube"
)

func TestParseJSON3(t *testing.T) {
	raw := `{"events":[
	 {"tStartMs":0,"dDurationMs":1000,"segs":[{"utf8":"\n"}]},
	 {"tStartMs":1000,"dDurationMs":3000,"segs":[{"utf8":"[Music]"}]},
	 {"tStartMs":4000,"dDurationMs":3000,"segs":[{"utf8":">> Hello there,\nmy friends."}]},
	 {"tStartMs":6500,"dDurationMs":2000,"segs":[{"utf8":"JOHN: Today we "},{"utf8":"build a boat.","tOffsetMs":1000}]},
	 {"tStartMs":9000,"dDurationMs":0,"segs":[{"utf8":"ignored"}]},
	 {"tStartMs":9000,"dDurationMs":1500,"segs":[{"utf8":"♪ (laughs) Really?"}]}
	]}`
	tr, err := ParseJSON3([]byte(raw))
	if err != nil {
		t.Fatal(err)
	}
	if tr.Model != CaptionModel || len(tr.Segments) != 3 {
		t.Fatalf("model %q, segments %+v", tr.Model, tr.Segments)
	}
	want := []string{"Hello there, my friends.", "JOHN: Today we build a boat.", "Really?"}
	for i, s := range tr.Segments {
		if s.Text != want[i] {
			t.Errorf("segment %d = %q, want %q", i, s.Text, want[i])
		}
	}
	// The overlapping event ends where the next one starts.
	if tr.Segments[0].E != 6.5 {
		t.Errorf("first segment ends at %v, want 6.5", tr.Segments[0].E)
	}
	// Words keep order, stay inside their event, and "build" starts at the segment offset.
	var prev float64
	for _, w := range tr.Words {
		if w.S < prev-1e-9 || w.E < w.S {
			t.Fatalf("word times out of order: %+v", tr.Words)
		}
		prev = w.E
		if w.W == "build" && w.S != 7.5 {
			t.Errorf("build starts at %v, want 7.5", w.S)
		}
	}
	if len(tr.Words) != 11 {
		t.Errorf("got %d words", len(tr.Words))
	}
	if _, err := ParseJSON3([]byte(`{"events":[{"tStartMs":0,"dDurationMs":900,"segs":[{"utf8":"[Music]"}]}]}`)); !errors.Is(err, ErrNoCaptions) {
		t.Errorf("music only: err %v", err)
	}
}

func TestCleanCaption(t *testing.T) {
	for in, want := range map[string]string{
		"(Music) Welcome back.":          "Welcome back.",
		"(LAUGHTER) No way.":             "No way.",
		"[upbeat music playing]\nSo,":    "So,",
		"OK: let's go":                   "OK: let's go",
		"at 5 PM: we left":               "at 5 PM: we left",
		"They said [the company] would.": "They said [the company] would.",
		"- Hi.\n- Hello.":                "Hi. Hello.",
		"a well-known fact - really":     "a well-known fact - really",
		">> Next speaker ♪♪":             "Next speaker",
	} {
		if got := cleanCaption(in); got != want {
			t.Errorf("cleanCaption(%q) = %q, want %q", in, got, want)
		}
	}
}

// fakeCaptions serves captions for the ids in has (one sentence every 3 s).
type fakeCaptions struct {
	has   map[string]float64
	fail  map[string]error
	calls int
}

func (f *fakeCaptions) Captions(_ context.Context, id, _ string) (stt.Transcript, error) {
	f.calls++
	if err := f.fail[id]; err != nil {
		return stt.Transcript{}, err
	}
	secs, ok := f.has[id]
	if !ok {
		return stt.Transcript{}, ErrNoCaptions
	}
	tr := stt.Transcript{Model: CaptionModel, Language: "en", Duration: secs}
	for s := 0.0; s+3 <= secs; s += 3 {
		text := fmt.Sprintf("So this is caption number %d, and it keeps going until here.", int(s))
		ws := strings.Fields(text)
		for i, w := range ws {
			at := s + float64(i)*2.8/float64(len(ws))
			tr.Words = append(tr.Words, segment.Word{W: w, S: at, E: at + 2.8/float64(len(ws))})
		}
		tr.Segments = append(tr.Segments, segment.Segment{Text: text, S: s, E: s + 2.8})
	}
	return tr, nil
}

func TestCaptionedVideosSkipWhisperAndGetBothCuts(t *testing.T) {
	its := items(600, 600, 600)
	its[0].Captions = true // creator captions in English
	its[2].Captions = true // flagged, but only non-English captions: back to Whisper
	h := newHarness(t, its, nil)
	caps := &fakeCaptions{has: map[string]float64{"vid00": 600}}
	h.r.Captions = caps
	sum, err := h.r.Run(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if sum.Processed != 3 {
		t.Fatalf("summary %+v", sum)
	}
	if h.groq.audio != 1200 { // vid01 and vid02 only
		t.Fatalf("groq audio %v, want 1200", h.groq.audio)
	}
	h.st.View(func(st *State) {
		if v := st.Videos["vid00"]; v.Source != "captions" {
			t.Errorf("vid00 source %q", v.Source)
		}
		if v := st.Videos["vid02"]; !v.NoCaptions || v.Source != "whisper" {
			t.Errorf("vid02 %+v", v)
		}
	})
	for _, id := range []string{"vid00", "vid01"} {
		var res Result
		if err := readJSON(h.p.Result(id), &res); err != nil {
			t.Fatal(err)
		}
		if res.Long == nil || len(res.Long.EN.Cues) == 0 || len(res.Long.VI.Lines) != len(res.Long.EN.Cues) {
			t.Fatalf("%s: long cut missing: %+v", id, res.Long)
		}
		if len(res.VI.Lines) != len(res.EN.Cues) || len(res.Long.EN.Cues) > len(res.EN.Cues) ||
			(id == "vid00" && len(res.Long.EN.Cues) == len(res.EN.Cues)) {
			t.Errorf("%s: short %d cues, long %d", id, len(res.EN.Cues), len(res.Long.EN.Cues))
		}
		if !strings.HasSuffix(res.Long.VI.ModelVersion, translate.PromptVersionLong) ||
			!strings.HasSuffix(res.VI.ModelVersion, "/"+translate.PromptVersion) {
			t.Errorf("%s: prompt versions %q / %q", id, res.VI.ModelVersion, res.Long.VI.ModelVersion)
		}
		for _, c := range res.Long.EN.Cues {
			if len([]rune(c.Text)) > segment.MaxChars {
				t.Errorf("long cue over two lines: %q", c.Text)
			}
		}
	}
}

func TestCaptionBacklogWaitsForTranslation(t *testing.T) {
	its := items(300, 300, 300, 300)
	caps := &fakeCaptions{has: map[string]float64{}}
	for i := range its {
		its[i].Captions = true
		caps.has[its[i].ID] = 300
	}
	zero := 0
	h := newHarness(t, its, &zero) // Gemini has no quota left today
	h.r.Captions = caps
	h.r.MaxBacklog = 2
	if _, err := h.r.Run(context.Background()); err != nil {
		t.Fatal(err)
	}
	if caps.calls != 2 {
		t.Fatalf("fetched captions %d times, want 2 (backlog cap)", caps.calls)
	}
	if h.groq.calls != 0 {
		t.Fatalf("groq used for captioned videos: %d calls", h.groq.calls)
	}
}

func TestAnnotateCaptionsPutsCaptionedFirst(t *testing.T) {
	v := func(id string, c bool) youtube.Video {
		x := vid(id, "UCa", 1, 10*time.Minute)
		x.Captions = c
		return x
	}
	yt := fakeYT{videos: map[string][]youtube.Video{"UCa": {v("a", false), v("b", true), v("c", false), v("d", true)}}}
	q := Queue{Items: []Item{{ID: "a"}, {ID: "b"}, {ID: "c"}, {ID: "d"}}}
	n, err := AnnotateCaptions(context.Background(), yt, &q)
	if err != nil || n != 2 {
		t.Fatalf("n=%d err=%v", n, err)
	}
	var got []string
	for _, it := range q.Items {
		got = append(got, it.ID)
	}
	if strings.Join(got, "") != "bdac" {
		t.Fatalf("order %v", got)
	}
}

func TestBrokenCaptionsFallBackToWhisperWithFullAttempts(t *testing.T) {
	its := items(300)
	its[0].Captions = true
	h := newHarness(t, its, nil)
	caps := &fakeCaptions{fail: map[string]error{"vid00": errors.New("yt-dlp captions: exit status 1: bad json")}}
	h.r.Captions = caps
	// Run 1: one failed caption try, then the run moves on (nothing for Whisper yet).
	if _, err := h.r.Run(context.Background()); err != nil {
		t.Fatal(err)
	}
	h.st.View(func(st *State) {
		if v := st.Videos["vid00"]; v.CaptionFails != 1 || v.NoCaptions || v.Attempts != 0 {
			t.Fatalf("after run 1: %+v", v)
		}
	})
	// Run 2: second failure gives up on captions; Whisper takes it in the same run.
	if _, err := h.r.Run(context.Background()); err != nil {
		t.Fatal(err)
	}
	h.st.View(func(st *State) {
		v := st.Videos["vid00"]
		if !v.NoCaptions || v.Attempts != 0 || v.Source != "whisper" || v.Stage != StageReady {
			t.Fatalf("after run 2: %+v", v)
		}
	})
}

func TestCachedShortCutIsNotTranslatedAgain(t *testing.T) {
	h := newHarness(t, items(120), nil)
	h.r.NoProcess = true
	if _, err := h.r.Run(context.Background()); err != nil {
		t.Fatal(err)
	}
	// The short cut was translated by an earlier run that then ran out of quota.
	var tr stt.Transcript
	if err := readJSON(h.p.Transcript("vid00"), &tr); err != nil {
		t.Fatal(err)
	}
	cues := segment.CutStyle(tr.Segments, tr.Words, segment.Short)
	var cached translate.Result
	for _, c := range cues {
		cached.Lines = append(cached.Lines, translate.Line{ID: c.ID, Text: "CACHED"})
	}
	cached.Model, cached.PromptVersion = "m", translate.PromptVersion
	if err := writeJSON(filepath.Join(h.p.VideoDir("vid00"), "translation-short.json"),
		map[string]any{"cues": len(cues), "result": cached}); err != nil {
		t.Fatal(err)
	}
	h.r.NoProcess = false
	if _, err := h.r.Run(context.Background()); err != nil {
		t.Fatal(err)
	}
	var res Result
	if err := readJSON(h.p.Result("vid00"), &res); err != nil {
		t.Fatal(err)
	}
	if res.VI.Lines[0].Text != "CACHED" || res.Long == nil || res.Long.VI.Lines[0].Text == "CACHED" {
		t.Fatalf("short %q, long %+v", res.VI.Lines[0].Text, res.Long)
	}
	if _, err := os.Stat(filepath.Join(h.p.VideoDir("vid00"), "translation-short.json")); !os.IsNotExist(err) {
		t.Errorf("cache not removed: %v", err)
	}
}
