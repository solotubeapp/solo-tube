// Package stt transcribes audio with Whisper large-v3 on Groq and converts the
// verbose_json response into the transcript format used by the pipeline.
package stt

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"mime/multipart"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/segment"
)

// Model is the only STT model allowed (plan: full Whisper large-v3, never turbo).
const Model = "whisper-large-v3"

// Transcript is the normalised STT result stored in the transcripts table.
type Transcript struct {
	Model    string            `json:"model"`
	Language string            `json:"language"`
	Duration float64           `json:"duration"`
	Words    []segment.Word    `json:"words"`
	Segments []segment.Segment `json:"segments"`
}

// GroqVerbose mirrors the fields we use from Groq's verbose_json response.
type GroqVerbose struct {
	Language string  `json:"language"`
	Duration float64 `json:"duration"`
	Words    []struct {
		Word  string  `json:"word"`
		Start float64 `json:"start"`
		End   float64 `json:"end"`
	} `json:"words"`
	Segments []struct {
		Start        float64 `json:"start"`
		End          float64 `json:"end"`
		Text         string  `json:"text"`
		AvgLogprob   float64 `json:"avg_logprob"`
		NoSpeechProb float64 `json:"no_speech_prob"`
	} `json:"segments"`
}

// FromGroq converts a Groq verbose_json payload. offset shifts all timestamps (for chunked audio).
func FromGroq(v GroqVerbose, offset float64) Transcript {
	t := Transcript{Model: Model, Language: normLang(v.Language), Duration: v.Duration}
	for _, w := range v.Words {
		t.Words = append(t.Words, segment.Word{W: strings.TrimSpace(w.Word), S: w.Start + offset, E: w.End + offset})
	}
	for _, s := range v.Segments {
		t.Segments = append(t.Segments, segment.Segment{
			Text: strings.TrimSpace(s.Text), S: s.Start + offset, E: s.End + offset,
			AvgLogprob: s.AvgLogprob, NoSpeechProb: s.NoSpeechProb,
		})
	}
	return t
}

// Append concatenates a later chunk onto t.
func (t *Transcript) Append(o Transcript) {
	t.Words = append(t.Words, o.Words...)
	t.Segments = append(t.Segments, o.Segments...)
	if o.Duration > 0 {
		t.Duration += o.Duration
	}
}

func normLang(l string) string {
	switch strings.ToLower(l) {
	case "english", "en":
		return "en"
	}
	return strings.ToLower(l)
}

// Groq calls the Groq OpenAI-compatible transcription endpoint.
type Groq struct {
	APIKey  string
	BaseURL string
	HTTP    *http.Client
}

// NewGroq returns a client with a long timeout (40-minute files take a while to upload).
func NewGroq(key string) *Groq {
	return &Groq{APIKey: key, BaseURL: "https://api.groq.com/openai/v1", HTTP: &http.Client{Timeout: 10 * time.Minute}}
}

// RateLimitError is returned on HTTP 429 so callers can back off for RetryAfter.
type RateLimitError struct{ RetryAfter time.Duration }

func (e *RateLimitError) Error() string {
	return fmt.Sprintf("groq rate limited, retry after %s", e.RetryAfter)
}

// TranscribeFile sends one audio file (<= 25 MB on the free tier) and returns its transcript.
func (g *Groq) TranscribeFile(ctx context.Context, path string, prompt string) (Transcript, error) {
	f, err := os.Open(path)
	if err != nil {
		return Transcript{}, err
	}
	defer f.Close()
	var body bytes.Buffer
	mw := multipart.NewWriter(&body)
	fw, err := mw.CreateFormFile("file", filepath.Base(path))
	if err != nil {
		return Transcript{}, err
	}
	if _, err := io.Copy(fw, f); err != nil {
		return Transcript{}, err
	}
	fields := map[string]string{
		"model":           Model,
		"response_format": "verbose_json",
		"language":        "en",
		"temperature":     "0",
	}
	if prompt != "" {
		fields["prompt"] = prompt
	}
	for k, v := range fields {
		_ = mw.WriteField(k, v)
	}
	_ = mw.WriteField("timestamp_granularities[]", "word")
	_ = mw.WriteField("timestamp_granularities[]", "segment")
	if err := mw.Close(); err != nil {
		return Transcript{}, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, g.BaseURL+"/audio/transcriptions", &body)
	if err != nil {
		return Transcript{}, err
	}
	req.Header.Set("Authorization", "Bearer "+g.APIKey)
	req.Header.Set("Content-Type", mw.FormDataContentType())
	resp, err := g.HTTP.Do(req)
	if err != nil {
		return Transcript{}, err
	}
	defer resp.Body.Close()
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 64<<20))
	if err != nil {
		return Transcript{}, err
	}
	if resp.StatusCode == http.StatusTooManyRequests {
		ra, _ := time.ParseDuration(resp.Header.Get("Retry-After") + "s")
		if ra <= 0 {
			ra = time.Minute
		}
		return Transcript{}, &RateLimitError{RetryAfter: ra}
	}
	if resp.StatusCode != http.StatusOK {
		return Transcript{}, fmt.Errorf("groq transcription: HTTP %d: %s", resp.StatusCode, truncate(string(raw), 300))
	}
	var v GroqVerbose
	if err := json.Unmarshal(raw, &v); err != nil {
		return Transcript{}, fmt.Errorf("decode groq response: %w", err)
	}
	return FromGroq(v, 0), nil
}

func truncate(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n] + "…"
}
