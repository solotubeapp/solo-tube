// Package llm is the provider-agnostic layer for text generation and embeddings.
// Gemini is the main provider; another provider only needs to implement Client.
package llm

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"math/rand/v2"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Request is one generation call.
type Request struct {
	Model  string
	System string
	Prompt string
	JSON   bool // ask for application/json output
	// Schema optionally constrains JSON output (OpenAPI-style subset, Gemini responseSchema).
	Schema      map[string]any
	Temperature float64 // 0 = provider default
	MaxTokens   int
}

// Usage is the token accounting of one call.
type Usage struct {
	Prompt     int `json:"prompt"`
	Output     int `json:"output"`
	Thoughts   int `json:"thoughts"`
	CachedRead int `json:"cached"`
}

// Add accumulates usage.
func (u *Usage) Add(o Usage) {
	u.Prompt += o.Prompt
	u.Output += o.Output
	u.Thoughts += o.Thoughts
	u.CachedRead += o.CachedRead
}

// Response is the generated text plus metadata.
type Response struct {
	Text         string
	Model        string // exact model version reported by the provider
	Usage        Usage
	FinishReason string
}

// Client generates text and embeddings.
type Client interface {
	Generate(ctx context.Context, r Request) (Response, error)
	Embed(ctx context.Context, model string, texts []string, dim int) ([][]float32, error)
}

// ErrTransient marks errors worth retrying (rate limits, overload, timeouts).
var ErrTransient = errors.New("transient llm error")

// ErrQuotaExhausted marks a quota that will not come back soon: Gemini's per-day
// request limit (the free tier's daily cap), or a rate limit whose retry delay is
// longer than LongRetryDelay. Retrying within a run is pointless, so the client stops
// at once and fails every call fast for a cool-down (see Gemini.call); batch jobs stop.
var ErrQuotaExhausted = errors.New("llm quota exhausted")

// LongRetryDelay is the longest retry delay a rate limit may ask for and still be
// waited out; a longer one counts as an exhausted quota.
const LongRetryDelay = 5 * time.Minute

// quotaCoolDown is how long calls fail fast after a per-day quota error that gave no
// retry delay (the server keeps serving, and checks again after it).
const quotaCoolDown = 10 * time.Minute

// Gemini talks to the Generative Language API.
type Gemini struct {
	APIKey     string
	BaseURL    string
	HTTP       *http.Client
	MaxRetries int

	mu             sync.Mutex
	exhaustedUntil time.Time
	exhaustedErr   error

	wait func(ctx context.Context, d time.Duration) error // backoff between attempts (tests); nil: sleep
}

// sleep waits d, or returns the context's error once it ends first.
func sleep(ctx context.Context, d time.Duration) error {
	t := time.NewTimer(d)
	defer t.Stop()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-t.C:
		return nil
	}
}

// NewGemini returns a Gemini client with retry and timeouts set.
func NewGemini(key string) *Gemini {
	return &Gemini{
		APIKey:     key,
		BaseURL:    "https://generativelanguage.googleapis.com/v1beta",
		HTTP:       &http.Client{Timeout: 5 * time.Minute},
		MaxRetries: 6,
	}
}

type gemPart struct {
	Text    string `json:"text,omitempty"`
	Thought bool   `json:"thought,omitempty"`
}

type gemContent struct {
	Role  string    `json:"role,omitempty"`
	Parts []gemPart `json:"parts"`
}

type gemReq struct {
	Contents          []gemContent   `json:"contents"`
	SystemInstruction *gemContent    `json:"systemInstruction,omitempty"`
	GenerationConfig  map[string]any `json:"generationConfig,omitempty"`
}

type gemResp struct {
	Candidates []struct {
		Content      gemContent `json:"content"`
		FinishReason string     `json:"finishReason"`
	} `json:"candidates"`
	UsageMetadata struct {
		PromptTokenCount        int `json:"promptTokenCount"`
		CandidatesTokenCount    int `json:"candidatesTokenCount"`
		ThoughtsTokenCount      int `json:"thoughtsTokenCount"`
		CachedContentTokenCount int `json:"cachedContentTokenCount"`
	} `json:"usageMetadata"`
	ModelVersion   string `json:"modelVersion"`
	PromptFeedback *struct {
		BlockReason string `json:"blockReason"`
	} `json:"promptFeedback"`
}

// Generate runs one generateContent call with retries on transient errors.
func (g *Gemini) Generate(ctx context.Context, r Request) (Response, error) {
	cfg := map[string]any{}
	if r.JSON {
		cfg["responseMimeType"] = "application/json"
		if r.Schema != nil {
			cfg["responseSchema"] = r.Schema
		}
	}
	if r.Temperature > 0 {
		cfg["temperature"] = r.Temperature
	}
	if r.MaxTokens > 0 {
		cfg["maxOutputTokens"] = r.MaxTokens
	}
	body := gemReq{Contents: []gemContent{{Role: "user", Parts: []gemPart{{Text: r.Prompt}}}}, GenerationConfig: cfg}
	if r.System != "" {
		body.SystemInstruction = &gemContent{Parts: []gemPart{{Text: r.System}}}
	}
	var out gemResp
	if err := g.call(ctx, "models/"+r.Model+":generateContent", body, &out); err != nil {
		return Response{}, err
	}
	if out.PromptFeedback != nil && out.PromptFeedback.BlockReason != "" {
		return Response{}, fmt.Errorf("gemini blocked prompt: %s", out.PromptFeedback.BlockReason)
	}
	if len(out.Candidates) == 0 {
		return Response{}, fmt.Errorf("%w: gemini returned no candidates", ErrTransient)
	}
	var sb strings.Builder
	for _, p := range out.Candidates[0].Content.Parts {
		if !p.Thought {
			sb.WriteString(p.Text)
		}
	}
	model := out.ModelVersion
	if model == "" {
		model = r.Model
	}
	return Response{
		Text:         sb.String(),
		Model:        model,
		FinishReason: out.Candidates[0].FinishReason,
		Usage: Usage{
			Prompt: out.UsageMetadata.PromptTokenCount, Output: out.UsageMetadata.CandidatesTokenCount,
			Thoughts: out.UsageMetadata.ThoughtsTokenCount, CachedRead: out.UsageMetadata.CachedContentTokenCount,
		},
	}, nil
}

// Embed returns one vector per text (batched by the API, max 100 per call).
func (g *Gemini) Embed(ctx context.Context, model string, texts []string, dim int) ([][]float32, error) {
	type embReq struct {
		Model                string     `json:"model"`
		Content              gemContent `json:"content"`
		TaskType             string     `json:"taskType,omitempty"`
		OutputDimensionality int        `json:"outputDimensionality,omitempty"`
	}
	var all [][]float32
	for start := 0; start < len(texts); start += 100 {
		end := min(start+100, len(texts))
		reqs := make([]embReq, 0, end-start)
		for _, t := range texts[start:end] {
			reqs = append(reqs, embReq{Model: "models/" + model, Content: gemContent{Parts: []gemPart{{Text: t}}},
				TaskType: "SEMANTIC_SIMILARITY", OutputDimensionality: dim})
		}
		var out struct {
			Embeddings []struct {
				Values []float32 `json:"values"`
			} `json:"embeddings"`
		}
		if err := g.call(ctx, "models/"+model+":batchEmbedContents", map[string]any{"requests": reqs}, &out); err != nil {
			return nil, err
		}
		if len(out.Embeddings) != end-start {
			return nil, fmt.Errorf("gemini embed: got %d vectors for %d texts", len(out.Embeddings), end-start)
		}
		for _, e := range out.Embeddings {
			all = append(all, normalize(e.Values))
		}
	}
	return all, nil
}

// normalize scales a vector to unit length (truncated Gemini embeddings are not normalised).
func normalize(v []float32) []float32 {
	var s float64
	for _, x := range v {
		s += float64(x) * float64(x)
	}
	if s == 0 {
		return v
	}
	n := float32(1 / math.Sqrt(s))
	out := make([]float32, len(v))
	for i, x := range v {
		out[i] = x * n
	}
	return out
}

// quotaError returns the error of a recent exhausted quota while its cool-down lasts.
func (g *Gemini) quotaError(now time.Time) error {
	g.mu.Lock()
	defer g.mu.Unlock()
	if now.Before(g.exhaustedUntil) {
		return g.exhaustedErr
	}
	return nil
}

func (g *Gemini) markExhausted(err error, retry time.Duration, now time.Time) {
	if retry <= 0 {
		retry = quotaCoolDown
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	g.exhaustedUntil, g.exhaustedErr = now.Add(retry), err
}

// gemError is the body of a Gemini API error (google.rpc.Status).
type gemError struct {
	Error struct {
		Code    int    `json:"code"`
		Message string `json:"message"`
		Status  string `json:"status"`
		Details []struct {
			Type       string `json:"@type"`
			RetryDelay string `json:"retryDelay"`
			Violations []struct {
				QuotaMetric string `json:"quotaMetric"`
				QuotaID     string `json:"quotaId"`
			} `json:"violations"`
		} `json:"details"`
	} `json:"error"`
}

// RateLimit is what a 429 response says about when to try again.
type RateLimit struct {
	RetryAfter time.Duration // 0 = not given
	Exhausted  bool          // per-day quota, or a retry delay over LongRetryDelay
	Reason     string        // short description for logs and errors
}

// ClassifyRateLimit reads a Gemini 429: the retry delay (RetryInfo or Retry-After)
// and whether the quota hit is a per-day one (QuotaFailure quotaId/quotaMetric such
// as "GenerateRequestsPerDayPerProjectPerModel-FreeTier", or a message naming a daily
// limit).
func ClassifyRateLimit(body []byte, h http.Header) RateLimit {
	var rl RateLimit
	var e gemError
	_ = json.Unmarshal(body, &e)
	daily := ""
	for _, d := range e.Error.Details {
		if d.RetryDelay != "" {
			if v, err := time.ParseDuration(d.RetryDelay); err == nil && v > 0 {
				rl.RetryAfter = v
			}
		}
		for _, v := range d.Violations {
			if daily == "" && (perDay(v.QuotaID) || perDay(v.QuotaMetric)) {
				daily = v.QuotaID
				if daily == "" {
					daily = v.QuotaMetric
				}
			}
		}
	}
	if daily == "" && perDay(e.Error.Message) {
		daily = "daily limit"
	}
	if rl.RetryAfter == 0 && h != nil {
		if v, err := strconv.Atoi(strings.TrimSpace(h.Get("Retry-After"))); err == nil && v > 0 {
			rl.RetryAfter = time.Duration(v) * time.Second
		}
	}
	switch {
	case daily != "":
		rl.Exhausted, rl.Reason = true, "per-day quota exhausted ("+daily+")"
	case rl.RetryAfter > LongRetryDelay:
		rl.Exhausted, rl.Reason = true, "quota exhausted, retry in "+rl.RetryAfter.Round(time.Second).String()
	default:
		rl.Reason = "rate limited"
	}
	return rl
}

// perDay reports whether a quota id, metric or message names a daily limit.
func perDay(s string) bool {
	l := strings.ToLower(s)
	return strings.Contains(l, "perday") || strings.Contains(l, "per_day") || strings.Contains(l, "per day") ||
		strings.Contains(l, "per-day") || strings.Contains(l, "daily")
}

func (g *Gemini) call(ctx context.Context, path string, body any, out any) error {
	if err := g.quotaError(time.Now()); err != nil {
		return err
	}
	payload, err := json.Marshal(body)
	if err != nil {
		return err
	}
	var lastErr error
	var hint time.Duration // retry delay asked for by the last 429
	for attempt := 0; attempt <= g.MaxRetries; attempt++ {
		if attempt > 0 {
			// Exponential backoff with jitter: 2s, 4s, 8s ... capped at 60s, or the
			// delay the server asked for.
			d := time.Duration(1<<attempt) * time.Second
			if d > 60*time.Second {
				d = 60 * time.Second
			}
			if hint > 0 {
				d = hint
			}
			d += time.Duration(rand.Int64N(int64(time.Second)))
			wait := g.wait
			if wait == nil {
				wait = sleep
			}
			if err := wait(ctx, d); err != nil {
				return err
			}
		}
		req, err := http.NewRequestWithContext(ctx, http.MethodPost, g.BaseURL+"/"+path, bytes.NewReader(payload))
		if err != nil {
			return err
		}
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("x-goog-api-key", g.APIKey)
		resp, err := g.HTTP.Do(req)
		if err != nil {
			if ctx.Err() != nil {
				return ctx.Err()
			}
			lastErr = fmt.Errorf("%w: %v", ErrTransient, err)
			continue
		}
		raw, rerr := io.ReadAll(io.LimitReader(resp.Body, 32<<20))
		resp.Body.Close()
		if rerr != nil {
			lastErr = fmt.Errorf("%w: read body: %v", ErrTransient, rerr)
			continue
		}
		switch {
		case resp.StatusCode == http.StatusOK:
			return json.Unmarshal(raw, out)
		case resp.StatusCode == http.StatusTooManyRequests:
			rl := ClassifyRateLimit(raw, resp.Header)
			if rl.Exhausted {
				err := fmt.Errorf("%w: gemini %s: %s", ErrQuotaExhausted, rl.Reason, clip(gemMessage(raw), 300))
				g.markExhausted(err, rl.RetryAfter, time.Now())
				return err
			}
			hint = rl.RetryAfter
			lastErr = fmt.Errorf("%w: gemini HTTP 429 (%s): %s", ErrTransient, rl.Reason, clip(gemMessage(raw), 200))
			continue
		case resp.StatusCode >= 500:
			hint = 0
			lastErr = fmt.Errorf("%w: gemini HTTP %d: %s", ErrTransient, resp.StatusCode, clip(string(raw), 200))
			continue
		default:
			return fmt.Errorf("gemini HTTP %d: %s", resp.StatusCode, clip(string(raw), 400))
		}
	}
	return lastErr
}

// gemMessage is the message of a Gemini error body, or the raw body.
func gemMessage(raw []byte) string {
	var e gemError
	if json.Unmarshal(raw, &e) == nil && e.Error.Message != "" {
		return e.Error.Message
	}
	return string(raw)
}

func clip(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n] + "…"
}

// DecodeJSON parses model output into v, tolerating a ```json fence around it.
func DecodeJSON(text string, v any) error {
	t := strings.TrimSpace(text)
	if strings.HasPrefix(t, "```") {
		t = strings.TrimPrefix(t, "```json")
		t = strings.TrimPrefix(t, "```")
		t = strings.TrimSuffix(strings.TrimSpace(t), "```")
	}
	return json.Unmarshal([]byte(t), v)
}
