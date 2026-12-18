package batch

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"net/http"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// pacific is the time zone Gemini's per-day quotas reset in (midnight Pacific).
var pacific = func() *time.Location {
	if l, err := time.LoadLocation("America/Los_Angeles"); err == nil {
		return l
	}
	return time.FixedZone("PST", -8*3600)
}()

// GeminiGate is an http.RoundTripper for the Gemini client that keeps generateContent
// calls inside the free tier: it spaces them to the per-minute limit, counts every
// attempt (retries included) against the per-day limit, stops at the daily cap without
// sending anything, and notices when Google reports the daily quota as used up.
// Embedding calls have their own quota and pass straight through.
type GeminiGate struct {
	Store       *Store
	PerDay      int
	MinInterval time.Duration
	Base        http.RoundTripper
	Now         func() time.Time
	Sleep       func(ctx context.Context, d time.Duration) error

	// TokensPerMinute caps the estimated input+output tokens sent in any 60 s
	// (free tier: 250K TPM; every translate call carries the whole transcript).
	TokensPerMinute int

	mu     sync.Mutex // serialises request starts (pacing)
	last   time.Time
	window []tokenUse
	denied atomic.Int64
}

type tokenUse struct {
	at time.Time
	n  int
}

// Denied counts requests refused by the daily cap since the gate was made.
func (g *GeminiGate) Denied() int64 { return g.denied.Load() }

// estimateTokens guesses a request's token cost: ~4 bytes per input token plus the
// output budget, capped (Gemini counts the output actually produced, usually far less).
func estimateTokens(body []byte) int {
	n := len(body) / 4
	if i := bytes.Index(body, []byte(`"maxOutputTokens":`)); i >= 0 {
		var v int
		fmt.Sscanf(string(body[i+len(`"maxOutputTokens":`):]), "%d", &v)
		n += min(v, 8000)
	} else {
		n += 2000
	}
	return n
}

func (g *GeminiGate) now() time.Time {
	if g.Now != nil {
		return g.Now()
	}
	return time.Now()
}

// quotaBody is what the gate answers instead of sending a request once the daily cap is
// reached; llm treats a 429 that mentions "PerDay" as ErrQuotaExhausted.
const quotaBody = `{"error":{"code":429,"message":"local cap: GenerateRequestsPerDayPerProjectPerModel reached","status":"RESOURCE_EXHAUSTED"}}`

func quotaResponse(req *http.Request) *http.Response {
	return &http.Response{
		StatusCode: http.StatusTooManyRequests, Status: "429 Too Many Requests",
		Header: http.Header{"Content-Type": {"application/json"}}, Body: io.NopCloser(strings.NewReader(quotaBody)),
		Request: req, ProtoMajor: 1, ProtoMinor: 1,
	}
}

// Remaining is how many generate requests are left today.
func (g *GeminiGate) Remaining() int {
	day := g.now().In(pacific).Format("2006-01-02")
	left := 0
	g.Store.View(func(st *State) {
		if st.Gemini.Day != day {
			left = g.PerDay
			return
		}
		if st.Gemini.Exhausted {
			return
		}
		left = max(0, g.PerDay-st.Gemini.Requests)
	})
	return left
}

// RoundTrip implements http.RoundTripper.
func (g *GeminiGate) RoundTrip(req *http.Request) (*http.Response, error) {
	base := g.Base
	if base == nil {
		base = http.DefaultTransport
	}
	if !strings.Contains(req.URL.Path, ":generateContent") {
		return base.RoundTrip(req)
	}
	var tokens int
	if req.Body != nil && req.GetBody != nil {
		if b, err := req.GetBody(); err == nil {
			raw, _ := io.ReadAll(io.LimitReader(b, 64<<20))
			b.Close()
			tokens = estimateTokens(raw)
		}
	}
	sleep := g.Sleep
	if sleep == nil {
		sleep = sleepCtx
	}
	g.mu.Lock()
	if wait := g.last.Add(g.MinInterval).Sub(g.now()); wait > 0 {
		if err := sleep(req.Context(), wait); err != nil {
			g.mu.Unlock()
			return nil, err
		}
	}
	if g.TokensPerMinute > 0 {
		for {
			now := g.now()
			used := 0
			keep := g.window[:0]
			for _, u := range g.window {
				if now.Sub(u.at) < time.Minute {
					keep = append(keep, u)
					used += u.n
				}
			}
			g.window = keep
			if len(g.window) == 0 || used+tokens <= g.TokensPerMinute {
				break
			}
			if err := sleep(req.Context(), g.window[0].at.Add(time.Minute).Sub(now)+time.Millisecond); err != nil {
				g.mu.Unlock()
				return nil, err
			}
		}
	}
	now := g.now()
	day := now.In(pacific).Format("2006-01-02")
	allowed := false
	err := g.Store.Do(func(st *State) {
		if st.Gemini.Day != day {
			st.Gemini = GeminiDay{Day: day}
		}
		if st.Gemini.Exhausted || st.Gemini.Requests >= g.PerDay {
			return
		}
		st.Gemini.Requests++
		st.Day(now).GeminiCalls++
		allowed = true
	})
	if allowed {
		g.last = now
		if g.TokensPerMinute > 0 {
			g.window = append(g.window, tokenUse{now, tokens})
		}
	} else {
		g.denied.Add(1)
	}
	g.mu.Unlock()
	if err != nil {
		return nil, err
	}
	if !allowed {
		return quotaResponse(req), nil
	}
	resp, err := base.RoundTrip(req)
	if err != nil || resp.StatusCode != http.StatusTooManyRequests {
		return resp, err
	}
	raw, rerr := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	resp.Body.Close()
	resp.Body = io.NopCloser(bytes.NewReader(raw))
	if rerr == nil && bytes.Contains(raw, []byte("PerDay")) {
		_ = g.Store.Do(func(st *State) {
			if st.Gemini.Day == day {
				st.Gemini.Exhausted = true
			}
			st.Day(now).RateLimited++
		})
	}
	return resp, nil
}

func sleepCtx(ctx context.Context, d time.Duration) error {
	if d <= 0 {
		return ctx.Err()
	}
	t := time.NewTimer(d)
	defer t.Stop()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-t.C:
		return nil
	}
}
