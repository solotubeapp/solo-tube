package pipeline

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/solotubeapp/solo-tube/backend/internal/config"
	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/segment"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// clipCues: 24 cues of 5 s each (ids 1..24, 0-120 s). Every third cue ends a sentence
// (ids 3, 6, 9 ...), the cue after it starts one.
func clipCues() []segment.Cue {
	var cues []segment.Cue
	for i := 1; i <= 24; i++ {
		t := "and the story goes on"
		switch i % 3 {
		case 1:
			t = "Then something happened"
		case 0:
			t = "and that was the end."
		}
		cues = append(cues, segment.Cue{ID: i, Start: float64(i-1) * 5, End: float64(i) * 5, Text: t})
	}
	return cues
}

func TestValidateClipsKeepsGoodClips(t *testing.T) {
	got, rej := ValidateClips(clipCues(), []ClipPick{
		{First: 1, Last: 6, Title: "", Score: 1.3},                   // 0-30 s, empty title, score clamped
		{First: 7, Last: 12, Title: "  A  good   one ", Score: 0.9},  // 30-60 s
		{First: 13, Last: 21, Title: "Another", Score: 0.7},          // 60-105 s
		{First: 22, Last: 24, Title: "too short", Score: 0.5},        // 15 s
		{First: 1, Last: 15, Title: "too long", Score: 0.5},          // 75 s
		{First: 5, Last: 9, Title: "mid-sentence start", Score: 0.5}, // cue 4 does not end a sentence
		{First: 4, Last: 11, Title: "mid-sentence end", Score: 0.5},  // cue 11 does not end one
		{First: 10, Last: 15, Title: "overlaps", Score: 0.6},         // overlaps 7-12, which scores higher
		{First: 99, Last: 100, Title: "unknown", Score: 0.9},
		{First: 9, Last: 4, Title: "reversed", Score: 0.9},
	})
	want := []store.ClipDraft{
		{StartSec: 0, EndSec: 30, FirstCue: 1, LastCue: 6, Title: "Then something happened", Quality: 1},
		{StartSec: 30, EndSec: 60, FirstCue: 7, LastCue: 12, Title: "A good one", Quality: 0.9},
		{StartSec: 60, EndSec: 105, FirstCue: 13, LastCue: 21, Title: "Another", Quality: 0.7},
	}
	if len(got) != len(want) {
		t.Fatalf("kept %+v, want %+v (rejected %+v)", got, want, rej)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Errorf("clip %d = %+v, want %+v", i, got[i], want[i])
		}
	}
	reasons := map[string]string{}
	for _, r := range rej {
		reasons[r.Pick.Title] = r.Reason
	}
	for title, want := range map[string]string{
		"too short": "too short", "too long": "too long", "mid-sentence start": "starts mid-sentence",
		"mid-sentence end": "ends mid-sentence", "overlaps": "overlaps a better clip", "unknown": "unknown cue id",
		"reversed": "last before first",
	} {
		if !strings.HasPrefix(reasons[title], want) {
			t.Errorf("%q rejected for %q, want %q", title, reasons[title], want)
		}
	}
}

func TestValidateClipsOverlapKeepsBetter(t *testing.T) {
	got, _ := ValidateClips(clipCues(), []ClipPick{
		{First: 4, Last: 9, Title: "lower", Score: 0.5},
		{First: 1, Last: 6, Title: "higher", Score: 0.9},
	})
	if len(got) != 1 || got[0].Title != "higher" {
		t.Fatalf("got %+v, want only the higher-scored clip", got)
	}
}

func TestValidateClipsLimitAndPromo(t *testing.T) {
	cues := clipCues()
	cues[12].Text = "This video is sponsored by Acme" // id 13
	var picks []ClipPick
	for first := 1; first <= 22; first += 3 {
		picks = append(picks, ClipPick{First: first, Last: first + 5, Title: "c", Score: 1 - float64(first)/100})
	}
	got, rej := ValidateClips(cues, picks)
	if len(got) > MaxClipsPerVid {
		t.Fatalf("kept %d clips, limit is %d", len(got), MaxClipsPerVid)
	}
	for _, c := range got {
		if c.FirstCue <= 13 && c.LastCue >= 13 {
			t.Errorf("promo clip kept: %+v", c)
		}
		if d := c.EndSec - c.StartSec; d < MinClipSec || d > MaxClipSec {
			t.Errorf("clip duration %v out of bounds", d)
		}
	}
	promo := false
	for _, r := range rej {
		promo = promo || strings.HasPrefix(r.Reason, "promo")
	}
	if !promo {
		t.Errorf("no promo rejection in %+v", rej)
	}
}

func TestSentenceBoundaries(t *testing.T) {
	for s, want := range map[string]bool{"Done.": true, "Really?": true, `He said "go."`: true, "Wow!)": true, "and so": false, "end,": false} {
		if endsSentence(s) != want {
			t.Errorf("endsSentence(%q) = %v", s, !want)
		}
	}
	for s, want := range map[string]bool{"The": true, "“Why": true, "1990 was": true, "and": false, "- So": true} {
		if startsSentence(s) != want {
			t.Errorf("startsSentence(%q) = %v", s, !want)
		}
	}
}

func TestCleanTitle(t *testing.T) {
	long := strings.Repeat("word ", 30)
	got := cleanTitle(long, "")
	if n := len([]rune(got)); n > maxClipTitleLen || !strings.HasSuffix(got, "…") {
		t.Fatalf("cleanTitle(long) = %q (%d runes)", got, n)
	}
	if got := cleanTitle(`"Quoted"`, ""); got != "Quoted" {
		t.Fatalf("quotes not trimmed: %q", got)
	}
}

// fakeGemini serves generateContent with a fixed model output and records the request.
func fakeGemini(t *testing.T, output string, got *map[string]any) *httptest.Server {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !strings.HasSuffix(r.URL.Path, ":generateContent") {
			http.NotFound(w, r)
			return
		}
		b, _ := io.ReadAll(r.Body)
		if got != nil {
			_ = json.Unmarshal(b, got)
		}
		_ = json.NewEncoder(w).Encode(map[string]any{
			"candidates":   []any{map[string]any{"content": map[string]any{"parts": []any{map[string]any{"text": output}}}, "finishReason": "STOP"}},
			"modelVersion": "fake-clips-1",
		})
	}))
	t.Cleanup(srv.Close)
	return srv
}

func TestPickClipsWithFakeLLM(t *testing.T) {
	var req map[string]any
	srv := fakeGemini(t, "```json\n"+`{"clips":[{"first":4,"last":9,"title":"The end","score":0.8},{"first":2,"last":3,"title":"bad","score":0.9}]}`+"\n```", &req)
	g := llm.NewGemini("test-key")
	g.BaseURL = srv.URL
	g.MaxRetries = 0
	p := &Pipeline{Cfg: config.Config{ClassifyModel: "fake"}, LLM: g}
	drafts, model, err := p.PickClips(context.Background(), store.VideoForPipeline{ID: "vid", Title: "T", DurationSec: 120}, clipCues())
	if err != nil {
		t.Fatal(err)
	}
	if len(drafts) != 1 || drafts[0].FirstCue != 4 || drafts[0].LastCue != 9 || drafts[0].Title != "The end" {
		t.Fatalf("drafts = %+v", drafts)
	}
	if model != "fake-clips-1/"+ClipsPromptVer {
		t.Fatalf("model = %q", model)
	}
	// The prompt lists every cue with its id and times, and asks for structured JSON.
	prompt := req["contents"].([]any)[0].(map[string]any)["parts"].([]any)[0].(map[string]any)["text"].(string)
	if !strings.Contains(prompt, "[1] 0.0-5.0: Then something happened") || !strings.Contains(prompt, "[24] 115.0-120.0:") {
		t.Fatalf("prompt missing cues:\n%s", prompt)
	}
	cfg := req["generationConfig"].(map[string]any)
	if cfg["responseMimeType"] != "application/json" || cfg["responseSchema"] == nil {
		t.Fatalf("not a structured-output request: %v", cfg)
	}
}

func TestPickClipsBadOutputAndShortVideo(t *testing.T) {
	srv := fakeGemini(t, "not json", nil)
	g := llm.NewGemini("k")
	g.BaseURL, g.MaxRetries = srv.URL, 0
	p := &Pipeline{Cfg: config.Config{ClassifyModel: "fake"}, LLM: g}
	if _, _, err := p.PickClips(context.Background(), store.VideoForPipeline{ID: "v"}, clipCues()); err == nil {
		t.Fatal("garbage model output accepted")
	}
	short := clipCues()[:3] // 15 s: no clip possible, and no model call
	p.LLM = nil
	drafts, _, err := p.PickClips(context.Background(), store.VideoForPipeline{ID: "v"}, short)
	if err != nil || len(drafts) != 0 {
		t.Fatalf("short video: %v %v", drafts, err)
	}
}
