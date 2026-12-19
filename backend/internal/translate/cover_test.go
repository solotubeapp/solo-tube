package translate

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"

	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/segment"
)

// scripted answers every request with handle; call counts requests.
type scripted struct {
	call   atomic.Int32
	handle func(n int32, r llm.Request) (llm.Response, error)
}

func (s *scripted) Generate(_ context.Context, r llm.Request) (llm.Response, error) {
	return s.handle(s.call.Add(1), r)
}

func (s *scripted) Embed(context.Context, string, []string, int) ([][]float32, error) {
	return nil, nil
}

// translation answers a translate request, letting keep decide per line (nil: drop it).
func translation(r llm.Request, keep func(id int, en string) *item) llm.Response {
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
		if it := keep(id, en[id]); it != nil {
			items = append(items, *it)
		}
	}
	b, _ := json.Marshal(items)
	return llm.Response{Text: string(b), Model: "fake"}
}

func isReview(r llm.Request) bool { return strings.Contains(r.System, "senior editor") }

// distinct cues: no two lines look alike, so a shifted echo never passes.
func distinct(n int) []segment.Cue {
	words := []string{"apples", "bridges", "candles", "dolphins", "engines", "forests", "glaciers", "harbors", "islands", "jungles"}
	out := make([]segment.Cue, n)
	for i := range out {
		out[i] = segment.Cue{ID: i + 1, Start: float64(i), End: float64(i) + 0.9,
			Text: fmt.Sprintf("We talk about %s and %s today", words[i%10], words[(i/10)%10])}
	}
	return out
}

func TestTranslateEdges(t *testing.T) {
	ctx := context.Background()
	if res, err := New(&scripted{}, Options{}).Translate(ctx, Meta{}, nil, "vi"); err != nil || len(res.Lines) != 0 {
		t.Fatal(res, err)
	}
	if LangName("xx") != "xx" || LangName("vi") != "Vietnamese" {
		t.Fatal("lang names")
	}
	if similarity("", "") != 1 {
		t.Fatal("empty similarity")
	}
}

// A shifted answer is re-keyed by its echoes; a line missing from a chunk comes back in
// the fill pass; review failures keep the translation.
func TestTranslateShiftFillAndReviewFailure(t *testing.T) {
	var mu sync.Mutex
	first := true
	s := &scripted{handle: func(_ int32, r llm.Request) (llm.Response, error) {
		if isReview(r) {
			return llm.Response{}, errors.New("review down")
		}
		mu.Lock()
		shift := first
		first = false
		mu.Unlock()
		whole := reRange.FindStringSubmatch(r.Prompt)[2] == "30" && reRange.FindStringSubmatch(r.Prompt)[1] == "1"
		return translation(r, func(id int, en string) *item {
			if id == 30 && whole { // left to the fill pass
				return nil
			}
			if shift {
				// Numbered one too low, each translation next to its own echo.
				return &item{ID: id - 1, EN: en, TR: "VI " + en}
			}
			return &item{ID: id, EN: en, TR: "VI " + en}
		}), nil
	}}
	res, err := New(s, Options{ChunkSize: 30}).Translate(context.Background(), Meta{}, distinct(40), "vi")
	if err != nil || len(res.Missing) != 0 || len(res.Fixes) != 0 {
		t.Fatalf("%v missing=%v", err, res.Missing)
	}
	for _, l := range res.Lines {
		if !strings.HasPrefix(l.Text, "VI We talk") || !strings.HasSuffix(l.Text, distinct(40)[l.ID-1].Text) {
			t.Fatalf("line %d = %q", l.ID, l.Text)
		}
	}
}

func TestTranslateChunkFailures(t *testing.T) {
	ctx := context.Background()
	// A later chunk that never answers fails the run.
	s := &scripted{handle: func(_ int32, r llm.Request) (llm.Response, error) {
		if strings.Contains(r.Prompt, "opening was already") {
			return llm.Response{}, errors.New("model down")
		}
		return translation(r, func(id int, en string) *item { return &item{ID: id, EN: en, TR: "VI " + en} }), nil
	}}
	if _, err := New(s, Options{ChunkSize: 5, MaxAttempts: 1}).Translate(ctx, Meta{}, distinct(10), "vi"); err == nil || !strings.Contains(err.Error(), "translate chunks") {
		t.Fatal(err)
	}
	// Malformed answers are retried; half-answers end as a partial result.
	s = &scripted{handle: func(n int32, r llm.Request) (llm.Response, error) {
		if isReview(r) {
			return llm.Response{Text: "not json"}, nil
		}
		if n == 1 {
			return llm.Response{Text: "not json"}, nil
		}
		return translation(r, func(id int, en string) *item {
			if id%2 == 0 {
				return nil
			}
			return &item{ID: id, EN: en, TR: "VI " + en}
		}), nil
	}}
	res, err := New(s, Options{ChunkSize: 50, MaxAttempts: 2}).Translate(ctx, Meta{}, distinct(10), "vi")
	if err != nil || len(res.Missing) != 5 || res.Retries < 2 {
		t.Fatalf("%v missing=%v retries=%d", err, res.Missing, res.Retries)
	}
	// A cancelled context stops the retries.
	cctx, cancel := context.WithCancel(ctx)
	s = &scripted{handle: func(int32, llm.Request) (llm.Response, error) {
		cancel()
		return llm.Response{}, errors.New("aborted")
	}}
	if _, err := New(s, Options{MaxAttempts: 3}).Translate(cctx, Meta{}, distinct(3), "vi"); err == nil || s.call.Load() != 1 {
		t.Fatalf("%v after %d calls", err, s.call.Load())
	}
}

func TestStyleReferenceKeepsTwentyFiveLines(t *testing.T) {
	ch := distinct(30)
	got := map[int]string{}
	for _, c := range ch {
		got[c.ID] = "VI"
	}
	if n := strings.Count(styleReference(ch, got), "=>"); n != 25 {
		t.Fatal(n)
	}
}
