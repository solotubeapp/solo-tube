package llm

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"
)

// Gemini's 429 bodies (google.rpc.Status with QuotaFailure and RetryInfo details).
const (
	perDay429    = `{"error":{"code":429,"message":"You exceeded your current quota, please check your plan and billing details. Quota exceeded for metric: generativelanguage.googleapis.com/generate_content_free_tier_requests, limit: 20, model: gemini-3.1-flash-lite\nPlease retry in 41.5s.","status":"RESOURCE_EXHAUSTED","details":[{"@type":"type.googleapis.com/google.rpc.QuotaFailure","violations":[{"quotaMetric":"generativelanguage.googleapis.com/generate_content_free_tier_requests","quotaId":"GenerateRequestsPerDayPerProjectPerModel-FreeTier","quotaDimensions":{"location":"global","model":"gemini-3.1-flash-lite"},"quotaValue":"20"}]},{"@type":"type.googleapis.com/google.rpc.Help","links":[{"description":"Learn more about Gemini API quotas","url":"https://ai.google.dev/gemini-api/docs/rate-limits"}]},{"@type":"type.googleapis.com/google.rpc.RetryInfo","retryDelay":"41s"}]}}`
	perMinute429 = `{"error":{"code":429,"message":"Quota exceeded for metric: generativelanguage.googleapis.com/generate_content_free_tier_requests, limit: 15","status":"RESOURCE_EXHAUSTED","details":[{"@type":"type.googleapis.com/google.rpc.QuotaFailure","violations":[{"quotaMetric":"generativelanguage.googleapis.com/generate_content_free_tier_requests","quotaId":"GenerateRequestsPerMinutePerProjectPerModel-FreeTier"}]},{"@type":"type.googleapis.com/google.rpc.RetryInfo","retryDelay":"0.05s"}]}}`
	longDelay429 = `{"error":{"code":429,"message":"Resource has been exhausted.","status":"RESOURCE_EXHAUSTED","details":[{"@type":"type.googleapis.com/google.rpc.RetryInfo","retryDelay":"3600s"}]}}`
	okBody       = `{"candidates":[{"content":{"parts":[{"text":"hi"}]},"finishReason":"STOP"}],"modelVersion":"m-001"}`
)

func TestClassifyRateLimit(t *testing.T) {
	h := http.Header{}
	h.Set("Retry-After", "7")
	cases := []struct {
		name      string
		body      string
		h         http.Header
		exhausted bool
		retry     time.Duration
	}{
		{"per day (quota id)", perDay429, nil, true, 41 * time.Second},
		{"per minute", perMinute429, nil, false, 50 * time.Millisecond},
		{"retry delay over the limit", longDelay429, nil, true, time.Hour},
		{"per day (metric)", `{"error":{"status":"RESOURCE_EXHAUSTED","details":[{"@type":"type.googleapis.com/google.rpc.QuotaFailure","violations":[{"quotaMetric":"generativelanguage.googleapis.com/generate_requests_per_day"}]}]}}`, nil, true, 0},
		{"daily in the message", `{"error":{"code":429,"message":"Daily limit exceeded","status":"RESOURCE_EXHAUSTED"}}`, nil, true, 0},
		{"Retry-After header", `{"error":{"code":429,"message":"slow down"}}`, h, false, 7 * time.Second},
		{"not JSON", `too many requests`, nil, false, 0},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			rl := ClassifyRateLimit([]byte(c.body), c.h)
			if rl.Exhausted != c.exhausted || rl.RetryAfter != c.retry || rl.Reason == "" {
				t.Fatalf("got %+v, want exhausted=%v retry=%v", rl, c.exhausted, c.retry)
			}
		})
	}
}

func fakeGemini(t *testing.T, handler func(n int32, w http.ResponseWriter)) (*Gemini, *atomic.Int32) {
	t.Helper()
	var hits atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		handler(hits.Add(1), w)
	}))
	t.Cleanup(srv.Close)
	g := NewGemini("k")
	g.BaseURL = srv.URL
	return g, &hits
}

// A per-day quota error stops at once (no retries, not transient) and every call
// in the cool-down fails without reaching the API.
func TestGeminiDailyQuotaFailsFast(t *testing.T) {
	g, hits := fakeGemini(t, func(_ int32, w http.ResponseWriter) {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusTooManyRequests)
		_, _ = w.Write([]byte(perDay429))
	})
	start := time.Now()
	_, err := g.Generate(context.Background(), Request{Model: "m", Prompt: "p"})
	if !errors.Is(err, ErrQuotaExhausted) || errors.Is(err, ErrTransient) {
		t.Fatalf("err = %v", err)
	}
	if took := time.Since(start); took > time.Second || hits.Load() != 1 {
		t.Fatalf("took %v with %d requests; want one request, no backoff", took, hits.Load())
	}
	for range 3 {
		if _, err := g.Generate(context.Background(), Request{Model: "m", Prompt: "p"}); !errors.Is(err, ErrQuotaExhausted) {
			t.Fatalf("call in cool-down: %v", err)
		}
	}
	if hits.Load() != 1 {
		t.Fatalf("calls in cool-down reached the API: %d requests", hits.Load())
	}
	// After the cool-down the API is asked again.
	g.mu.Lock()
	g.exhaustedUntil = time.Now().Add(-time.Second)
	g.mu.Unlock()
	_, _ = g.Generate(context.Background(), Request{Model: "m", Prompt: "p"})
	if hits.Load() != 2 {
		t.Fatalf("after the cool-down: %d requests", hits.Load())
	}
}

// A per-minute 429 is retried after the delay the server asks for.
func TestGeminiRateLimitRetriesWithServerDelay(t *testing.T) {
	g, hits := fakeGemini(t, func(n int32, w http.ResponseWriter) {
		w.Header().Set("Content-Type", "application/json")
		if n == 1 {
			w.WriteHeader(http.StatusTooManyRequests)
			_, _ = w.Write([]byte(perMinute429))
			return
		}
		_, _ = w.Write([]byte(okBody))
	})
	start := time.Now()
	r, err := g.Generate(context.Background(), Request{Model: "m", Prompt: "p"})
	if err != nil || r.Text != "hi" || hits.Load() != 2 {
		t.Fatalf("resp=%+v err=%v hits=%d", r, err, hits.Load())
	}
	// 50 ms asked + up to 1 s jitter, instead of the 2 s default backoff.
	if took := time.Since(start); took > 1500*time.Millisecond {
		t.Fatalf("retry took %v", took)
	}
}

// A retry delay beyond LongRetryDelay is not waited out.
func TestGeminiLongRetryDelayIsExhausted(t *testing.T) {
	g, hits := fakeGemini(t, func(_ int32, w http.ResponseWriter) {
		w.WriteHeader(http.StatusTooManyRequests)
		_, _ = w.Write([]byte(longDelay429))
	})
	if _, err := g.Generate(context.Background(), Request{Model: "m", Prompt: "p"}); !errors.Is(err, ErrQuotaExhausted) || hits.Load() != 1 {
		t.Fatalf("err=%v hits=%d", err, hits.Load())
	}
	g.mu.Lock()
	until := time.Until(g.exhaustedUntil)
	g.mu.Unlock()
	if until < 59*time.Minute {
		t.Fatalf("cool-down %v, want the server's hour", until)
	}
}
