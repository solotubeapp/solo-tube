package batch

// Review tests: each asserts the behaviour the design asks for. Tests named
// TestReviewBug* currently FAIL and demonstrate a bug; the others pass and confirm
// a property that was suspected but holds.

import (
	"context"
	"errors"
	"net/http"
	"os"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/stt"
)

// A network failure while downloading (after the Shorts check succeeded) must not
// mark the video failed; today the run retries it back to back and fails it in one run.
func TestReviewBugTransientFetchErrorFailsVideoInOneRun(t *testing.T) {
	h := newHarness(t, items(300), nil)
	h.media.fail["vid00"] = errors.New("yt-dlp: exit status 1: ERROR: Unable to download webpage: <urlopen error [Errno 8] nodename nor servname provided>")
	if _, err := h.r.Run(context.Background()); err != nil {
		t.Fatal(err)
	}
	var v VideoState
	h.st.View(func(st *State) {
		if p := st.Videos["vid00"]; p != nil {
			v = *p
		}
	})
	if v.Stage == StageFailed || v.Attempts != 0 {
		t.Fatalf("one run with the network down marked the video failed (attempts=%d): %s", v.Attempts, v.LastError)
	}
}

// Groq unreachable (Wi-Fi drops after the Shorts check): same, and each attempt
// re-downloads the video.
func TestReviewBugGroqNetworkErrorFailsVideoInOneRun(t *testing.T) {
	h := newHarness(t, items(300), nil)
	h.groq.failNext = 1000
	if _, err := h.r.Run(context.Background()); err != nil {
		t.Fatal(err)
	}
	if s := stage(h, "vid00"); s == StageFailed {
		t.Fatalf("one run with Groq unreachable marked the video failed (downloads: %d)", len(h.media.tmpDir))
	}
}

type errRT struct{}

func (errRT) RoundTrip(*http.Request) (*http.Response, error) {
	return nil, errors.New("dial tcp: lookup generativelanguage.googleapis.com: no such host")
}

// Gemini unreachable for three hourly runs turns an already transcribed video (Groq
// quota spent) into a terminal "failed".
func TestReviewBugGeminiOfflineFailsTranscribedVideo(t *testing.T) {
	h := newHarness(t, items(300), nil)
	h.r.NoProcess = true
	if _, err := h.r.Run(context.Background()); err != nil {
		t.Fatal(err)
	}
	if s := stage(h, "vid00"); s != StageTranscribed {
		t.Fatalf("setup: stage %q", s)
	}
	h.r.NoProcess, h.r.NoTranscribe = false, true
	h.r.Gate.Base = errRT{}
	h.r.Pipe.LLM.(*llm.Gemini).MaxRetries = 0 // keep the test fast (real backoff sleeps)
	for run := 0; run < 3; run++ {
		h.r.triedProcess = nil // a new process each hour in production
		if _, err := h.r.Run(context.Background()); err != nil {
			t.Fatal(err)
		}
		h.clk.Sleep(context.Background(), time.Hour)
	}
	var v VideoState
	h.st.View(func(st *State) { v = *st.Videos["vid00"] })
	if v.Stage != StageTranscribed {
		t.Fatalf("3 offline runs: stage %q, process attempts %d (%s)", v.Stage, v.ProcessAttempts, v.LastError)
	}
}

// Crash window: transcript.json written and parts removed, state not yet updated.
// The next run should notice the transcript instead of paying Groq again.
func TestReviewBugTranscriptOnDiskIsTranscribedAgain(t *testing.T) {
	h := newHarness(t, items(1300), nil)
	h.r.NoProcess = true
	if _, err := h.r.Run(context.Background()); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(h.p.Transcript("vid00")); err != nil {
		t.Fatal(err)
	}
	_ = h.st.Do(func(st *State) { st.Videos["vid00"].Stage = "" }) // state write lost
	calls := h.groq.calls
	h.clk.Sleep(context.Background(), 24*time.Hour)
	if _, err := h.r.Run(context.Background()); err != nil {
		t.Fatal(err)
	}
	if n := h.groq.calls - calls; n > 0 {
		t.Fatalf("transcript already on disk, yet %d Groq requests were spent again", n)
	}
}

// PlanChunks can leave a last chunk of a fraction of a second (billed as 10 s, and
// tiny clips make Whisper hallucinate or Groq reject them).
func TestReviewBugPlanChunksTinyTail(t *testing.T) {
	spans := PlanChunks(690.2, []Silence{{689.8, 690.0}}, 600, 690)
	last := spans[len(spans)-1]
	if last.Len() < 5 {
		t.Fatalf("last chunk is %.2f s long: %+v", last.Len(), spans)
	}
}

// stt that always answers with a non-retryable client error.
type badRequestSTT struct{ calls int }

func (s *badRequestSTT) Transcribe(context.Context, string, string) (stt.Transcript, stt.Limits, error) {
	s.calls++
	return stt.Transcript{}, stt.Limits{LimitRequests: 100, RemainingRequests: 100 - s.calls, LimitAudio: 1800,
			RemainingAudio: 1800, ResetRequests: -1, ResetAudio: -1},
		&stt.HTTPError{Status: 400, Body: `{"error":{"message":"could not process file - is it a valid media file?"}}`}
}

// A 400 from Groq will not go away by retrying, but costs 3 (groqCall) x 3 (attempts)
// requests out of 100 per day.
func TestReviewBugGroq4xxBurnsDailyRequests(t *testing.T) {
	h := newHarness(t, items(300), nil)
	bad := &badRequestSTT{}
	h.r.STT = bad
	if _, err := h.r.Run(context.Background()); err != nil {
		t.Fatal(err)
	}
	if bad.calls > 2 {
		t.Fatalf("a permanent HTTP 400 used %d of the 100 daily Groq requests", bad.calls)
	}
}

// Confirms: the Gemini gate never lets more than PerDay requests through, even with
// many goroutines (run with -race).
func TestReviewGeminiGateConcurrentCap(t *testing.T) {
	now := time.Date(2026, 12, 18, 12, 0, 0, 0, time.UTC)
	st, _ := newTestStore(t, now)
	var sent atomic.Int32
	base := rtFunc(func(r *http.Request) (*http.Response, error) {
		sent.Add(1)
		return &http.Response{StatusCode: 200, Body: http.NoBody, Header: http.Header{}, Request: r}, nil
	})
	g := &GeminiGate{Store: st, PerDay: 10, MinInterval: time.Millisecond, Base: base,
		Now: time.Now, Sleep: func(context.Context, time.Duration) error { return nil }}
	var wg sync.WaitGroup
	var denied atomic.Int32
	for i := 0; i < 40; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			req, _ := http.NewRequest(http.MethodPost, "https://x/v1beta/models/m:generateContent", nil)
			resp, err := g.RoundTrip(req)
			if err == nil && resp.StatusCode == http.StatusTooManyRequests {
				denied.Add(1)
			}
		}()
	}
	wg.Wait()
	if sent.Load() != 10 || denied.Load() != 30 || g.Remaining() != 0 {
		t.Fatalf("sent %d denied %d remaining %d", sent.Load(), denied.Load(), g.Remaining())
	}
}

type rtFunc func(*http.Request) (*http.Response, error)

func (f rtFunc) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }
