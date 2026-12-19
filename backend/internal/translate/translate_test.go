package translate

import (
	"context"
	"encoding/json"
	"fmt"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"testing"

	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/segment"
)

// fakeLLM answers translate prompts by echoing "VI:<english>" for the requested ids,
// with optional misbehaviour to exercise the safety nets.
type fakeLLM struct {
	mu        sync.Mutex
	calls     int
	shiftOnce bool // first translate call returns lines shifted by one
	dropID    int  // never translate this id
	reviewFix map[int]string
}

var reRange = regexp.MustCompile(`cue ids into \w+: (\d+) to (\d+)`)
var reLine = regexp.MustCompile(`(?m)^(\d+) \| [\d.]+ \| (.*)$`)

func (f *fakeLLM) Generate(_ context.Context, r llm.Request) (llm.Response, error) {
	f.mu.Lock()
	f.calls++
	shift := f.shiftOnce
	f.shiftOnce = false
	f.mu.Unlock()
	if strings.Contains(r.System, "senior editor") {
		var out []map[string]any
		for id, tr := range f.reviewFix {
			out = append(out, map[string]any{"id": id, "tr": tr, "why": "test"})
		}
		b, _ := json.Marshal(out)
		return llm.Response{Text: string(b), Model: "fake", Usage: llm.Usage{Prompt: 10, Output: 5}}, nil
	}
	m := reRange.FindStringSubmatch(r.Prompt)
	lo, _ := strconv.Atoi(m[1])
	hi, _ := strconv.Atoi(m[2])
	en := map[int]string{}
	for _, l := range reLine.FindAllStringSubmatch(r.Prompt, -1) {
		id, _ := strconv.Atoi(l[1])
		en[id] = l[2]
	}
	var items []item
	for id := lo; id <= hi; id++ {
		if id == f.dropID {
			continue
		}
		src := en[id]
		if shift {
			src = en[id+1]
		}
		items = append(items, item{ID: id, EN: src, TR: "VI:" + src})
	}
	b, _ := json.Marshal(items)
	return llm.Response{Text: "```json\n" + string(b) + "\n```", Model: "fake", Usage: llm.Usage{Prompt: 100, Output: 50}}, nil
}

func (f *fakeLLM) Embed(context.Context, string, []string, int) ([][]float32, error) { return nil, nil }

func cues(n int) []segment.Cue {
	out := make([]segment.Cue, n)
	for i := range out {
		out[i] = segment.Cue{ID: i + 1, Start: float64(i) * 2, End: float64(i)*2 + 1.8, Text: fmt.Sprintf("This is English cue number %d.", i+1)}
	}
	return out
}

func TestTranslateAllChunks(t *testing.T) {
	f := &fakeLLM{}
	tr := New(f, Options{Model: "fake", ChunkSize: 10})
	res, err := tr.Translate(context.Background(), Meta{Title: "T", Channel: "C"}, cues(35), "vi")
	if err != nil {
		t.Fatal(err)
	}
	if len(res.Lines) != 35 || len(res.Missing) != 0 {
		t.Fatalf("lines=%d missing=%v", len(res.Lines), res.Missing)
	}
	for i, l := range res.Lines {
		want := fmt.Sprintf("VI:This is English cue number %d.", i+1)
		if l.ID != i+1 || l.Text != want {
			t.Fatalf("line %d = %+v, want %q", i, l, want)
		}
	}
	if res.Usage.Prompt == 0 || res.PromptVersion != PromptVersion {
		t.Errorf("bookkeeping missing: %+v", res)
	}
}

func TestTranslateRejectsShiftedLines(t *testing.T) {
	f := &fakeLLM{shiftOnce: true}
	res, err := New(f, Options{Model: "fake", ChunkSize: 50}).Translate(context.Background(), Meta{}, cues(20), "vi")
	if err != nil {
		t.Fatal(err)
	}
	// The echo proves which line each translation belongs to: the answer is re-keyed by
	// echo (or retried); either way no line may end up next to the wrong cue.
	for i, l := range res.Lines {
		if !strings.HasSuffix(l.Text, fmt.Sprintf("number %d.", i+1)) {
			t.Fatalf("line %d is shifted: %q", l.ID, l.Text)
		}
	}
}

func TestTranslateReportsMissingAndAppliesFixes(t *testing.T) {
	f := &fakeLLM{dropID: 7, reviewFix: map[int]string{3: "fixed three", 999: "not a cue"}}
	res, err := New(f, Options{Model: "fake", ChunkSize: 50}).Translate(context.Background(), Meta{}, cues(12), "vi")
	if err != nil {
		t.Fatal(err)
	}
	if len(res.Missing) != 1 || res.Missing[0] != 7 {
		t.Errorf("missing = %v, want [7]", res.Missing)
	}
	if res.Lines[2].Text != "fixed three" {
		t.Errorf("fix not applied: %q", res.Lines[2].Text)
	}
	if len(res.Fixes) != 1 || res.Fixes[0].Before == "" {
		t.Errorf("fixes = %+v", res.Fixes)
	}
}

func TestEchoMatches(t *testing.T) {
	cases := []struct {
		a, b string
		ok   bool
	}{
		{"Hello, world!", "hello world", true},
		{"It's a Motorola phone.", "Its a Motorola phone", true},
		{"The first empire rose in Mesopotamia.", "Then it collapsed within a century.", false},
		{"", "", true},
	}
	for _, c := range cases {
		if got := echoMatches(c.a, c.b); got != c.ok {
			t.Errorf("echoMatches(%q, %q) = %v, want %v", c.a, c.b, got, c.ok)
		}
	}
}

func TestMatchItemsRecoversOffByOneIDs(t *testing.T) {
	want := map[int]string{10: "first line here", 11: "second line here", 12: "third line here"}
	items := []item{{ID: 11, EN: "first line here", TR: "một"}, {ID: 12, EN: "second line here", TR: "hai"}, {ID: 13, EN: "third line here", TR: "ba"}}
	if _, sh := matchItems(items, want, 0, strictEcho); sh == 0 {
		t.Fatal("expected shifted lines at offset 0")
	}
	out, sh := matchItems(items, want, -1, strictEcho)
	if sh != 0 || out[10] != "một" || out[12] != "ba" {
		t.Fatalf("offset -1: %v shifted=%d", out, sh)
	}
}
