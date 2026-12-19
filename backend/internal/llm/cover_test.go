package llm

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"math"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// noWait records the backoff delays instead of sleeping.
func noWait(g *Gemini) *[]time.Duration {
	var delays []time.Duration
	g.wait = func(_ context.Context, d time.Duration) error {
		delays = append(delays, d)
		return nil
	}
	return &delays
}

type roundTrip func(*http.Request) (*http.Response, error)

func (f roundTrip) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

type badBody struct{}

func (badBody) Read([]byte) (int, error) { return 0, errors.New("connection reset") }
func (badBody) Close() error             { return nil }

func TestGenerateResponses(t *testing.T) {
	var got gemReq
	g, _ := fakeGeminiReq(t, func(n int32, r *http.Request, w http.ResponseWriter) {
		_ = json.NewDecoder(r.Body).Decode(&got)
		switch n {
		case 1:
			_, _ = w.Write([]byte(`{"candidates":[{"content":{"parts":[{"text":"thinking","thought":true},{"text":"{\"a\":1}"}]},"finishReason":"STOP"}],
				"usageMetadata":{"promptTokenCount":3,"candidatesTokenCount":4,"thoughtsTokenCount":5,"cachedContentTokenCount":6}}`))
		case 2:
			_, _ = w.Write([]byte(`{"promptFeedback":{"blockReason":"SAFETY"}}`))
		default:
			_, _ = w.Write([]byte(`{"candidates":[]}`))
		}
	})
	r, err := g.Generate(context.Background(), Request{Model: "m", System: "sys", Prompt: "p", JSON: true,
		Schema: map[string]any{"type": "object"}, Temperature: 0.2, MaxTokens: 10})
	if err != nil || r.Text != `{"a":1}` || r.Model != "m" || r.Usage != (Usage{Prompt: 3, Output: 4, Thoughts: 5, CachedRead: 6}) {
		t.Fatalf("%+v %v", r, err)
	}
	cfg := got.GenerationConfig
	if got.SystemInstruction == nil || got.SystemInstruction.Parts[0].Text != "sys" || cfg["responseMimeType"] != "application/json" ||
		cfg["responseSchema"] == nil || cfg["temperature"] != 0.2 || cfg["maxOutputTokens"] != float64(10) {
		t.Fatalf("request %+v", got)
	}
	if _, err := g.Generate(context.Background(), Request{Model: "m"}); err == nil || !strings.Contains(err.Error(), "blocked prompt: SAFETY") {
		t.Fatalf("blocked: %v", err)
	}
	if _, err := g.Generate(context.Background(), Request{Model: "m"}); !errors.Is(err, ErrTransient) {
		t.Fatalf("no candidates: %v", err)
	}
	// A schema that cannot be encoded is reported before any request.
	if _, err := g.Generate(context.Background(), Request{Model: "m", JSON: true, Schema: map[string]any{"bad": make(chan int)}}); err == nil {
		t.Fatal("unencodable schema accepted")
	}
}

func fakeGeminiReq(t *testing.T, handler func(n int32, r *http.Request, w http.ResponseWriter)) (*Gemini, *atomic.Int32) {
	t.Helper()
	var hits atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		handler(hits.Add(1), r, w)
	}))
	t.Cleanup(srv.Close)
	g := NewGemini("k")
	g.BaseURL = srv.URL
	return g, &hits
}

func TestEmbed(t *testing.T) {
	var sizes []int
	g, _ := fakeGeminiReq(t, func(_ int32, r *http.Request, w http.ResponseWriter) {
		var body struct {
			Requests []struct {
				Content gemContent `json:"content"`
			} `json:"requests"`
		}
		_ = json.NewDecoder(r.Body).Decode(&body)
		sizes = append(sizes, len(body.Requests))
		type vec struct {
			Values []float32 `json:"values"`
		}
		var out struct {
			Embeddings []vec `json:"embeddings"`
		}
		for _, q := range body.Requests {
			switch q.Content.Parts[0].Text {
			case "zero":
				out.Embeddings = append(out.Embeddings, vec{Values: []float32{0, 0}})
			case "short":
				continue // the API returned fewer vectors than asked
			default:
				out.Embeddings = append(out.Embeddings, vec{Values: []float32{3, 4}})
			}
		}
		_ = json.NewEncoder(w).Encode(out)
	})
	texts := make([]string, 150)
	for i := range texts {
		texts[i] = "t"
	}
	texts[149] = "zero"
	vs, err := g.Embed(context.Background(), "e", texts, 2)
	if err != nil || len(vs) != 150 || len(sizes) != 2 || sizes[0] != 100 || sizes[1] != 50 {
		t.Fatalf("%d vectors, batches %v, %v", len(vs), sizes, err)
	}
	if math.Abs(float64(vs[0][0])-0.6) > 1e-6 || math.Abs(float64(vs[0][1])-0.8) > 1e-6 || vs[149][0] != 0 {
		t.Fatalf("normalised %v %v", vs[0], vs[149])
	}
	if _, err := g.Embed(context.Background(), "e", []string{"t", "short"}, 2); err == nil || !strings.Contains(err.Error(), "got 1 vectors for 2 texts") {
		t.Fatalf("short: %v", err)
	}
	g.BaseURL = "http://\x7f"
	if _, err := g.Embed(context.Background(), "e", []string{"t"}, 2); err == nil {
		t.Fatal("bad base URL accepted")
	}
}

// Transport errors, unreadable bodies and 5xx are retried with a capped exponential
// backoff; the last error is returned once the retries are spent.
func TestRetriesAndBackoff(t *testing.T) {
	g := NewGemini("k")
	delays := noWait(g)
	var n atomic.Int32
	g.HTTP = &http.Client{Transport: roundTrip(func(r *http.Request) (*http.Response, error) {
		switch n.Add(1) {
		case 1:
			return nil, errors.New("dial refused")
		case 2:
			return &http.Response{StatusCode: 200, Body: badBody{}, Header: http.Header{}}, nil
		default:
			return &http.Response{StatusCode: 503, Body: io.NopCloser(strings.NewReader(strings.Repeat("x", 500))), Header: http.Header{}}, nil
		}
	})}
	_, err := g.Generate(context.Background(), Request{Model: "m"})
	if !errors.Is(err, ErrTransient) || !strings.Contains(err.Error(), "HTTP 503") || !strings.HasSuffix(err.Error(), "…") || n.Load() != 7 {
		t.Fatalf("err %v after %d attempts", err, n.Load())
	}
	if len(*delays) != 6 {
		t.Fatalf("delays %v", *delays)
	}
	for i, d := range *delays {
		base := time.Duration(1<<(i+1)) * time.Second
		if i == 5 {
			base = 60 * time.Second // 64 s capped
		}
		if d < base || d >= base+time.Second {
			t.Errorf("delay %d = %v, want %v + jitter", i+1, d, base)
		}
	}

	// A client error is not retried, and its message is the raw body when not JSON.
	n.Store(0)
	g.HTTP = &http.Client{Transport: roundTrip(func(r *http.Request) (*http.Response, error) {
		n.Add(1)
		return &http.Response{StatusCode: 400, Body: io.NopCloser(strings.NewReader("bad request")), Header: http.Header{}}, nil
	})}
	if _, err := g.Generate(context.Background(), Request{Model: "m"}); err == nil || err.Error() != "gemini HTTP 400: bad request" || n.Load() != 1 {
		t.Fatalf("400: %v (%d attempts)", err, n.Load())
	}
	if m := gemMessage([]byte("not json")); m != "not json" {
		t.Fatal(m)
	}
}

func TestCancelledDuringBackoff(t *testing.T) {
	g := NewGemini("k")
	ctx, cancel := context.WithCancel(context.Background())
	g.HTTP = &http.Client{Transport: roundTrip(func(r *http.Request) (*http.Response, error) {
		cancel()
		return &http.Response{StatusCode: 503, Body: io.NopCloser(strings.NewReader("busy")), Header: http.Header{}}, nil
	})}
	if _, err := g.Generate(ctx, Request{Model: "m"}); !errors.Is(err, context.Canceled) {
		t.Fatalf("err %v", err)
	}
	// The default wait sleeps, or stops when the context ends.
	if err := sleep(context.Background(), time.Millisecond); err != nil {
		t.Fatal(err)
	}
}

func TestCancelledDuringRequest(t *testing.T) {
	g := NewGemini("k")
	ctx, cancel := context.WithCancel(context.Background())
	g.HTTP = &http.Client{Transport: roundTrip(func(r *http.Request) (*http.Response, error) {
		cancel()
		return nil, errors.New("aborted")
	})}
	if _, err := g.Generate(ctx, Request{Model: "m"}); !errors.Is(err, context.Canceled) || errors.Is(err, ErrTransient) {
		t.Fatalf("err %v", err)
	}
}

func TestSmallHelpers(t *testing.T) {
	u := Usage{Prompt: 1, Output: 2, Thoughts: 3, CachedRead: 4}
	u.Add(Usage{Prompt: 1, Output: 1, Thoughts: 1, CachedRead: 1})
	if u != (Usage{Prompt: 2, Output: 3, Thoughts: 4, CachedRead: 5}) {
		t.Fatal(u)
	}
	// A daily quota error without a retry delay cools down for quotaCoolDown.
	g := NewGemini("k")
	now := time.Now()
	g.markExhausted(ErrQuotaExhausted, 0, now)
	if g.quotaError(now.Add(quotaCoolDown-time.Second)) == nil || g.quotaError(now.Add(quotaCoolDown)) != nil {
		t.Fatal("cool-down")
	}
	var v struct{ A int }
	for _, s := range []string{"```json\n{\"A\": 1}\n```", "```{\"A\": 1}```", " {\"A\": 1} "} {
		v.A = 0
		if err := DecodeJSON(s, &v); err != nil || v.A != 1 {
			t.Fatalf("%q: %v %v", s, v, err)
		}
	}
	if err := DecodeJSON("```json nope```", &v); err == nil {
		t.Fatal("bad JSON accepted")
	}
}
