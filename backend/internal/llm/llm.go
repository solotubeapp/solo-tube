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
	"strings"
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

// ErrQuotaExhausted marks a daily quota that is used up (free tier requests per day).
// Retrying before the quota resets only burns time, so it is returned at once.
var ErrQuotaExhausted = errors.New("llm daily quota exhausted")

// Gemini talks to the Generative Language API.
type Gemini struct {
	APIKey     string
	BaseURL    string
	HTTP       *http.Client
	MaxRetries int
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

func (g *Gemini) call(ctx context.Context, path string, body any, out any) error {
	payload, err := json.Marshal(body)
	if err != nil {
		return err
	}
	var lastErr error
	for attempt := 0; attempt <= g.MaxRetries; attempt++ {
		if attempt > 0 {
			// Exponential backoff with jitter: 2s, 4s, 8s ... capped at 60s.
			d := time.Duration(1<<attempt) * time.Second
			if d > 60*time.Second {
				d = 60 * time.Second
			}
			d += time.Duration(rand.Int64N(int64(time.Second)))
			select {
			case <-ctx.Done():
				return ctx.Err()
			case <-time.After(d):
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
		case resp.StatusCode == http.StatusTooManyRequests && strings.Contains(string(raw), "PerDay"):
			return fmt.Errorf("%w: gemini HTTP 429: %s", ErrQuotaExhausted, clip(string(raw), 300))
		case resp.StatusCode == http.StatusTooManyRequests || resp.StatusCode >= 500:
			lastErr = fmt.Errorf("%w: gemini HTTP %d: %s", ErrTransient, resp.StatusCode, clip(string(raw), 200))
			continue
		default:
			return fmt.Errorf("gemini HTTP %d: %s", resp.StatusCode, clip(string(raw), 400))
		}
	}
	return lastErr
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
