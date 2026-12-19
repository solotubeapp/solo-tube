package explain

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/llm"
)

// fakeLLM answers explain prompts. Batch prompts get one item per requested id
// (minus drop); follow-up prompts get a follow-up answer. bad makes the next N
// answers unusable.
type fakeLLM struct {
	mu      sync.Mutex
	calls   int
	batches int
	bad     int
	drop    map[int]bool
	fail    error
	last    llm.Request
}

var reIDs = regexp.MustCompile(`line ids separately: ([\d, ]+)\.`)

func answerJSON(id int, term string) map[string]any {
	return map[string]any{
		"id": id, "meaning": fmt.Sprintf("Ý chính của câu %d.", id),
		"points": []any{
			map[string]any{"term": term, "kind": "word", "explain": "giải thích", "example": map[string]any{"en": "I commute by train.", "tr": "Tôi đi làm bằng tàu."}},
			map[string]any{"term": "", "kind": "word", "explain": "dropped: no term"},
		},
		"tip": "Mẹo nhỏ.", "suggestions": []any{"Give me 2 more examples", "Give me 2 more examples", "How do I pronounce it?", "third one"},
	}
}

func (f *fakeLLM) Generate(_ context.Context, r llm.Request) (llm.Response, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.calls++
	f.last = r
	if f.fail != nil {
		return llm.Response{}, f.fail
	}
	if f.bad > 0 {
		f.bad--
		return llm.Response{Text: `{"meaning": ""}`, Model: "fake"}, nil
	}
	usage := llm.Usage{Prompt: 100, Output: 60}
	if strings.Contains(r.Prompt, "The learner's question:") {
		b, _ := json.Marshal(map[string]any{"answer": "Trả lời **commute**.", "examples": []any{map[string]any{"en": "Ex.", "tr": "Ví dụ."}}, "suggestions": []any{"More?"}})
		return llm.Response{Text: string(b), Model: "fake", Usage: usage}, nil
	}
	if m := reIDs.FindStringSubmatch(r.Prompt); m != nil {
		f.batches++
		var items []any
		for _, s := range strings.Split(m[1], ", ") {
			id, _ := strconv.Atoi(s)
			if f.drop[id] {
				continue
			}
			items = append(items, answerJSON(id, "commute"))
		}
		b, _ := json.Marshal(items)
		return llm.Response{Text: "```json\n" + string(b) + "\n```", Model: "fake", Usage: usage}, nil
	}
	b, _ := json.Marshal(answerJSON(0, "commute"))
	return llm.Response{Text: string(b), Model: "fake", Usage: usage}, nil
}

func (f *fakeLLM) Embed(context.Context, string, []string, int) ([][]float32, error) { return nil, nil }

func testInput() Input {
	lines := []Line{
		{ID: 1, Start: 0, End: 2, EN: "Hi.", TR: "Chào."},
		{ID: 2, Start: 2, End: 4, EN: "Welcome back to the channel.", TR: "Chào mừng trở lại kênh."},
		{ID: 3, Start: 4, End: 7, EN: "My daily commute costs more than my lunch.", TR: "Tiền đi lại mỗi ngày còn đắt hơn bữa trưa."},
		{ID: 4, Start: 7, End: 9, EN: "Yeah.", TR: "Ừ."},
		{ID: 5, Start: 9, End: 12, EN: "So I figured out a cheaper way.", TR: "Nên mình đã tìm ra cách rẻ hơn."},
		{ID: 6, Start: 12, End: 15, EN: `Let's see "how" it works.`, TR: ""},
	}
	return Input{VideoID: "vid00000001", Title: "Why London is expensive", Channel: "Test", Lines: lines, Index: 2, Lang: "vi"}
}

func TestBuildExplainPrompt(t *testing.T) {
	in := testInput()
	in.Focus = "commute"
	sys, user := BuildExplainPrompt(in)
	for _, want := range []string{"Vietnamese", `"bạn"`, "meaning", "suggestions", "ENGLISH"} {
		if !strings.Contains(sys, want) {
			t.Errorf("system prompt lacks %q", want)
		}
	}
	if strings.Contains(sys, "{{") || strings.Contains(user, "{{") {
		t.Fatalf("unfilled placeholder:\n%s\n%s", sys, user)
	}
	for _, want := range []string{
		`Video: "Why London is expensive" by Test.`,
		">>> My daily commute costs more than my lunch. => Tiền đi lại mỗi ngày còn đắt hơn bữa trưa.",
		"    Welcome back to the channel.", // context before
		`Let's see "how" it works. => -`,   // context after, missing translation
		`tapped the word "commute"`,
	} {
		if !strings.Contains(user, want) {
			t.Errorf("user prompt lacks %q:\n%s", want, user)
		}
	}
	in.Focus = ""
	if _, user := BuildExplainPrompt(in); strings.Contains(user, "tapped") {
		t.Error("focus line without a focus word")
	}
}

func TestContextWindowBounds(t *testing.T) {
	in := testInput()
	in.Index = 0
	_, user := BuildExplainPrompt(in)
	if !strings.Contains(user, ">>> Hi. => Chào.") || strings.Contains(user, "Let's see") {
		t.Fatalf("window at start wrong:\n%s", user)
	}
	in.Index = 5
	_, user = BuildExplainPrompt(in)
	if strings.Contains(user, "Hi. =>") || !strings.Contains(user, ">>> Let's see") || !strings.Contains(user, `"Let's see 'how' it works."`) {
		t.Fatalf("window at end wrong:\n%s", user)
	}
}

func TestExplainParsesAndCleans(t *testing.T) {
	f := &fakeLLM{}
	e := &Explainer{LLM: f, Model: "m"}
	a, meta, err := e.Explain(context.Background(), testInput())
	if err != nil {
		t.Fatal(err)
	}
	if a.Meaning == "" || len(a.Points) != 1 || a.Points[0].Example == nil {
		t.Fatalf("bad answer: %+v", a)
	}
	if want := []string{"Give me 2 more examples", "How do I pronounce it?"}; fmt.Sprint(a.Suggestions) != fmt.Sprint(want) {
		t.Fatalf("suggestions = %v, want deduped and capped %v", a.Suggestions, want)
	}
	if meta.Model != "fake" || meta.Usage.Prompt != 100 {
		t.Fatalf("meta = %+v", meta)
	}
	if !f.last.JSON || f.last.Schema == nil || f.last.Model != "m" {
		t.Fatalf("request must ask for schema JSON: %+v", f.last)
	}
}

func TestExplainRetriesBadOutput(t *testing.T) {
	f := &fakeLLM{bad: 1}
	e := &Explainer{LLM: f, Model: "m"}
	if _, _, err := e.Explain(context.Background(), testInput()); err != nil {
		t.Fatalf("second attempt should succeed: %v", err)
	}
	if f.calls != 2 {
		t.Fatalf("calls = %d, want 2", f.calls)
	}
	f = &fakeLLM{bad: 5}
	e = &Explainer{LLM: f, Model: "m", MaxAttempts: 3}
	if _, _, err := e.Explain(context.Background(), testInput()); !errors.Is(err, ErrBadOutput) || f.calls != 3 {
		t.Fatalf("err = %v calls = %d, want ErrBadOutput after 3", err, f.calls)
	}
}

func TestExplainTransportError(t *testing.T) {
	f := &fakeLLM{fail: errors.New("boom")}
	e := &Explainer{LLM: f, Model: "m"}
	if _, _, err := e.Explain(context.Background(), testInput()); err == nil || f.calls != 2 {
		t.Fatalf("err = %v calls = %d", err, f.calls)
	}
	in := testInput()
	in.Index = 99
	if _, _, err := e.Explain(context.Background(), in); err == nil {
		t.Fatal("out of range index accepted")
	}
}

func TestFollowUp(t *testing.T) {
	f := &fakeLLM{}
	e := &Explainer{LLM: f, Model: "m"}
	first := Answer{Meaning: "Ý chính.", Points: []Point{{Term: "commute", Kind: "word", Explain: "x"}}}
	hist := []Turn{{Question: `What does "commute" mean?`, Answer: FollowupAnswer{Answer: "Đi làm."}}}
	a, _, err := e.FollowUp(context.Background(), testInput(), first, hist, "Give me 2 more examples")
	if err != nil {
		t.Fatal(err)
	}
	if a.Answer == "" || len(a.Examples) != 1 {
		t.Fatalf("bad follow-up: %+v", a)
	}
	p := f.last.Prompt
	for _, want := range []string{`"meaning":"Ý chính."`, `Earlier question: "What does 'commute' mean?"`, `The learner's question: "Give me 2 more examples"`, ">>> My daily commute"} {
		if !strings.Contains(p, want) {
			t.Errorf("follow-up prompt lacks %q:\n%s", want, p)
		}
	}
}

func TestCleanBounds(t *testing.T) {
	long := strings.Repeat("á ", 1000)
	a := Answer{Meaning: long, Points: make([]Point, 6)}
	for i := range a.Points {
		a.Points[i] = Point{Term: "t", Kind: "WEIRD", Explain: "e", Example: &Example{EN: "", TR: "x"}}
	}
	c := a.Clean()
	if n := len([]rune(c.Meaning)); n > 600 || !strings.HasSuffix(c.Meaning, "…") {
		t.Fatalf("meaning not clipped: %d runes", n)
	}
	if len(c.Points) != maxPoints || c.Points[0].Kind != "word" || c.Points[0].Example != nil {
		t.Fatalf("points not cleaned: %+v", c.Points[0])
	}
	if (Answer{}).Validate() == nil {
		t.Fatal("empty answer validated")
	}
	fa := FollowupAnswer{Answer: "  a \n b ", Examples: []Example{{EN: "1"}, {EN: ""}, {EN: "2"}, {EN: "3"}, {EN: "4"}}}.Clean()
	if fa.Answer != "a b" || len(fa.Examples) != 3 {
		t.Fatalf("follow-up not cleaned: %+v", fa)
	}
}

func TestCoversFocusAndNormalize(t *testing.T) {
	a := Answer{Points: []Point{{Term: "costs more than"}, {Term: "figure out"}, {Term: "Commute (n.)"}}}
	for w, want := range map[string]bool{"commute": true, "costs": true, "figure": true, "lunch": false, "": true} {
		if got := a.CoversFocus(w); got != want {
			t.Errorf("CoversFocus(%q) = %v, want %v", w, got, want)
		}
	}
	for in, want := range map[string]string{"Commute,": "commute", " don’t ": "don't", "well-known": "well-known", "<b>": "", "ngựa": "", strings.Repeat("a", 41): ""} {
		if got := NormalizeFocus(in); got != want {
			t.Errorf("NormalizeFocus(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestLocate(t *testing.T) {
	in := testInput()
	if got, err := Locate(in, 5, 0); err != nil || got.Line().ID != 5 {
		t.Fatalf("by cue: %v %+v", err, got.Line())
	}
	if got, err := Locate(in, -1, 4.2); err != nil || got.Line().ID != 3 {
		t.Fatalf("by time: %v", err)
	}
	if _, err := Locate(in, -1, 100); !errors.Is(err, ErrNoLine) {
		t.Fatalf("far time: %v", err)
	}
	if _, err := Locate(in, 42, 0); !errors.Is(err, ErrNoLine) {
		t.Fatalf("unknown cue: %v", err)
	}
}

func TestPendingSkipsFillersAndDone(t *testing.T) {
	in := testInput()
	chunks, lines, cached := Pending(in, map[int]string{3: in.Lines[2].EN, 5: "an older line"}, 2, false)
	// Explainable: 2, 3, 5, 6 ("Hi." and "Yeah." are fillers). 3 done; 5 changed.
	if lines != 4 || cached != 1 || fmt.Sprint(chunks) != "[[1 4] [5]]" {
		t.Fatalf("chunks=%v lines=%d cached=%d", chunks, lines, cached)
	}
	chunks, _, cached = Pending(in, map[int]string{3: in.Lines[2].EN}, 10, true)
	if cached != 0 || len(chunks[0]) != 4 {
		t.Fatalf("force: chunks=%v cached=%d", chunks, cached)
	}
}

func TestExplainManyBatchesAndFallsBack(t *testing.T) {
	f := &fakeLLM{drop: map[int]bool{5: true}}
	e := &Explainer{LLM: f, Model: "m"}
	in := testInput()
	got, meta, err := e.ExplainMany(context.Background(), in, []int{1, 2, 4})
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != 3 || got[2].Meaning != "Ý chính của câu 2." {
		t.Fatalf("answers = %+v", got)
	}
	// One batch call for ids 2,3,5; id 5 missing from the batch -> one single call.
	if f.batches != 1 || f.calls != 2 {
		t.Fatalf("batches=%d calls=%d", f.batches, f.calls)
	}
	if meta.Usage.Prompt != 200 {
		t.Fatalf("usage not summed: %+v", meta.Usage)
	}
	sys, user := BuildBatchPrompt(in, []int{1, 2, 4})
	if !strings.Contains(sys, "BATCH MODE") || !strings.Contains(user, "3 | My daily commute") || !strings.Contains(user, "ids separately: 2, 3, 5.") {
		t.Fatalf("batch prompt:\n%s", user)
	}
}

func TestGenerateStaticResumable(t *testing.T) {
	dir := t.TempDir()
	path := StaticPath(dir, "vid00000001", "vi")
	f := &fakeLLM{}
	e := &Explainer{LLM: f, Model: "m"}
	in := testInput()
	st, err := e.GenerateStatic(context.Background(), in, path, BatchOptions{Lang: "vi", BatchSize: 2, Concurrency: 2})
	if err != nil {
		t.Fatal(err)
	}
	if st.Generated != 4 || st.Lines != 4 || st.Failed != 0 {
		t.Fatalf("stats = %+v", st)
	}
	sf, err := ReadStatic(path)
	if err != nil || len(sf.Items) != 4 || sf.PromptVersion != PromptVersion || sf.Items[0].ID != 2 || sf.Items[0].Start != 2 {
		t.Fatalf("file = %+v, %v", sf, err)
	}
	// Second run: nothing to do, no calls.
	calls := f.calls
	st, err = e.GenerateStatic(context.Background(), in, path, BatchOptions{Lang: "vi", BatchSize: 2})
	if err != nil || st.Generated != 0 || st.Cached != 4 || f.calls != calls {
		t.Fatalf("resume: %+v %v calls %d->%d", st, err, calls, f.calls)
	}
	// A changed line is regenerated; a removed line's answer is dropped.
	in.Lines[2].EN = "My daily commute costs a lot."
	in.Lines = in.Lines[:5]
	st, err = e.GenerateStatic(context.Background(), in, path, BatchOptions{Lang: "vi"})
	if err != nil || st.Generated != 1 {
		t.Fatalf("changed line: %+v %v", st, err)
	}
	sf, _ = ReadStatic(path)
	if len(sf.Items) != 3 {
		t.Fatalf("items after change = %d, want 3", len(sf.Items))
	}
}

func TestLoadSubsInput(t *testing.T) {
	dir := t.TempDir()
	subs := filepath.Join(dir, "subs")
	sf := SubsFile{VideoID: "vid00000001", Lang: "vi", Cues: testInput().Lines}
	b, _ := json.Marshal(sf)
	writeFile(t, filepath.Join(subs, "vid00000001.vi.json"), b)
	writeFile(t, filepath.Join(subs, "other.en.json"), []byte(`{}`))
	writeFile(t, filepath.Join(dir, "catalog.json"), []byte(`{"videos":[{"id":"vid00000001","title":"T","channel":{"title":"C"}}]}`))
	files, err := SubsFiles(subs, "vi")
	if err != nil || len(files) != 1 {
		t.Fatalf("files = %v %v", files, err)
	}
	titles, err := CatalogTitles(filepath.Join(dir, "catalog.json"))
	if err != nil {
		t.Fatal(err)
	}
	in, err := LoadSubsInput(files[0], titles)
	if err != nil || in.Title != "T" || in.Channel != "C" || len(in.Lines) != 6 || in.Lines[2].TR == "" {
		t.Fatalf("input = %+v %v", in, err)
	}
}

func writeFile(t *testing.T, path string, b []byte) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, b, 0o644); err != nil {
		t.Fatal(err)
	}
}

// TestGeminiWire runs the real Gemini client against a fake HTTP server: the request
// carries the system prompt and responseSchema, and a 503 is retried.
func TestGeminiWire(t *testing.T) {
	var hits atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		n := hits.Add(1)
		if n == 1 {
			http.Error(w, "overloaded", http.StatusServiceUnavailable)
			return
		}
		if !strings.HasSuffix(r.URL.Path, "/models/gem-test:generateContent") || r.Header.Get("x-goog-api-key") != "k" {
			t.Errorf("bad request %s", r.URL.Path)
		}
		body, _ := io.ReadAll(r.Body)
		var req struct {
			SystemInstruction struct {
				Parts []struct{ Text string } `json:"parts"`
			} `json:"systemInstruction"`
			GenerationConfig map[string]any `json:"generationConfig"`
		}
		_ = json.Unmarshal(body, &req)
		if req.GenerationConfig["responseMimeType"] != "application/json" || req.GenerationConfig["responseSchema"] == nil {
			t.Errorf("generationConfig = %v", req.GenerationConfig)
		}
		if len(req.SystemInstruction.Parts) == 0 || !strings.Contains(req.SystemInstruction.Parts[0].Text, "English teacher") {
			t.Error("system prompt missing")
		}
		ans, _ := json.Marshal(answerJSON(0, "commute"))
		resp := map[string]any{
			"candidates":    []any{map[string]any{"content": map[string]any{"parts": []any{map[string]any{"text": string(ans)}}}, "finishReason": "STOP"}},
			"usageMetadata": map[string]any{"promptTokenCount": 500, "candidatesTokenCount": 120},
			"modelVersion":  "gem-test-001",
		}
		_ = json.NewEncoder(w).Encode(resp)
	}))
	defer srv.Close()
	g := llm.NewGemini("k")
	g.BaseURL = srv.URL
	g.MaxRetries = 2
	e := &Explainer{LLM: g, Model: "gem-test", Timeout: 10 * time.Second}
	// The retry waits ~2 s of backoff.
	a, meta, err := e.Explain(context.Background(), testInput())
	if err != nil {
		t.Fatal(err)
	}
	if a.Meaning == "" || meta.Model != "gem-test-001" || meta.Usage.Prompt != 500 || hits.Load() != 2 {
		t.Fatalf("answer=%+v meta=%+v hits=%d", a, meta, hits.Load())
	}
}

// A per-day quota error from Gemini stops a pre-generation run at once: no retries,
// no line-by-line fallback, calls in flight cancelled, answers already made saved,
// and a progress line logged per finished call.
func TestRunStopsOnDailyQuota(t *testing.T) {
	const perDay = `{"error":{"code":429,"message":"Quota exceeded for metric: generativelanguage.googleapis.com/generate_content_free_tier_requests, limit: 20","status":"RESOURCE_EXHAUSTED","details":[{"@type":"type.googleapis.com/google.rpc.QuotaFailure","violations":[{"quotaId":"GenerateRequestsPerDayPerProjectPerModel-FreeTier"}]},{"@type":"type.googleapis.com/google.rpc.RetryInfo","retryDelay":"30s"}]}}`
	var hits atomic.Int32
	answerer := &fakeLLM{}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if hits.Add(1) > 1 {
			w.WriteHeader(http.StatusTooManyRequests)
			_, _ = w.Write([]byte(perDay))
			return
		}
		var req struct {
			Contents []struct {
				Parts []struct{ Text string } `json:"parts"`
			} `json:"contents"`
		}
		_ = json.NewDecoder(r.Body).Decode(&req)
		out, _ := answerer.Generate(r.Context(), llm.Request{Prompt: req.Contents[0].Parts[0].Text})
		_ = json.NewEncoder(w).Encode(map[string]any{
			"candidates": []any{map[string]any{"content": map[string]any{"parts": []any{map[string]any{"text": out.Text}}}, "finishReason": "STOP"}},
		})
	}))
	defer srv.Close()
	g := llm.NewGemini("k")
	g.BaseURL = srv.URL
	e := &Explainer{LLM: g, Model: "m", Timeout: 10 * time.Second, MaxAttempts: 3}

	in := testInput()
	extra := in.Lines
	for i := range 10 { // enough lines for several calls
		extra = append(extra, Line{ID: 100 + i, Start: float64(20 + i), EN: "This is one more useful line.", TR: "x"})
	}
	in.Lines = extra
	var mu sync.Mutex
	var logs []string
	logf := func(format string, args ...any) {
		mu.Lock()
		defer mu.Unlock()
		logs = append(logs, fmt.Sprintf(format, args...))
	}
	path := StaticPath(t.TempDir(), in.VideoID, "vi")
	start := time.Now()
	st, err := e.GenerateStatic(context.Background(), in, path, BatchOptions{Lang: "vi", BatchSize: 2, Concurrency: 1, Logf: logf})
	if !errors.Is(err, llm.ErrQuotaExhausted) {
		t.Fatalf("err = %v", err)
	}
	if took := time.Since(start); took > 2*time.Second {
		t.Fatalf("run took %v after the quota ran out", took)
	}
	if hits.Load() != 2 {
		t.Fatalf("requests = %d, want 2 (one answered call, one quota error, nothing after)", hits.Load())
	}
	if st.Generated != 2 {
		t.Fatalf("stats = %+v", st)
	}
	sf, _ := ReadStatic(path)
	if len(sf.Items) != 2 {
		t.Fatalf("saved %d answers, want the 2 made before the quota ran out", len(sf.Items))
	}
	joined := strings.Join(logs, "\n")
	if !strings.Contains(joined, "call 1/7 done (lines 2-3): 2 answers, 0 failed") || !strings.Contains(joined, "per-day quota exhausted") {
		t.Fatalf("logs:\n%s", joined)
	}
}
