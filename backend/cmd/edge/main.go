// Command edge is the home-network agent. YouTube blocks datacenter IPs, so audio is
// fetched from a residential connection: the agent leases a queued video from the API,
// downloads its audio with yt-dlp to a temp dir, re-encodes it to 16 kHz mono Opus,
// transcribes it with Whisper large-v3 on Groq, posts the transcript and deletes the
// audio. Audio never leaves this machine except to the STT provider.
//
// Env: SOLOTUBE_API (e.g. https://api.watchsolotube.com), EDGE_TOKEN, GROQ_API_KEY,
// EDGE_NAME (default hostname), YTDLP (default yt-dlp), FFMPEG (default ffmpeg).
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/app"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/stt"
)

type agent struct {
	api, token, name string
	ytdlp, ffmpeg    string
	groq             *stt.Groq
	http             *http.Client
	log              *slog.Logger

	shortsURL string                                                                 // prefix of the /shorts/ probe
	tmpRoot   string                                                                 // parent of the per-job temp dir ("" = OS default)
	idle      time.Duration                                                          // wait after an empty or failed lease
	sleep     func(ctx context.Context, d time.Duration)                             // waits d or until ctx ends
	exec      func(ctx context.Context, name string, args ...string) ([]byte, error) // runs yt-dlp / ffmpeg
}

// permanentError marks failures that retrying will not fix (private video, Short...).
type permanentError struct{ msg string }

func (e permanentError) Error() string { return e.msg }

// exit is os.Exit; tests replace it.
var exit = os.Exit

func main() { exit(run(context.Background(), os.Args[1:], os.Getenv)) }

// run configures the agent from getenv and works until ctx ends (or after one job with
// -once). It returns the process exit code.
func run(parent context.Context, args []string, getenv func(string) string) int {
	log := app.NewLogger("edge")
	a, err := newAgent(getenv, log)
	if err != nil {
		log.Error(err.Error())
		return 2
	}
	ctx, stop := signal.NotifyContext(parent, os.Interrupt, syscall.SIGTERM)
	defer stop()
	a.loop(ctx, len(args) > 0 && args[0] == "-once")
	return 0
}

func newAgent(getenv func(string) string, log *slog.Logger) (*agent, error) {
	name := getenv("EDGE_NAME")
	if name == "" {
		name, _ = os.Hostname()
	}
	a := &agent{
		api: strings.TrimRight(getenv("SOLOTUBE_API"), "/"), token: getenv("EDGE_TOKEN"), name: name,
		ytdlp: envOr(getenv, "YTDLP", "yt-dlp"), ffmpeg: envOr(getenv, "FFMPEG", "ffmpeg"),
		groq: stt.NewGroq(getenv("GROQ_API_KEY")), http: &http.Client{Timeout: 2 * time.Minute}, log: log,
		shortsURL: "https://www.youtube.com/shorts/", idle: 30 * time.Second, sleep: sleep, exec: runCmd,
	}
	if a.api == "" || a.token == "" || a.groq.APIKey == "" {
		return nil, errors.New("SOLOTUBE_API, EDGE_TOKEN and GROQ_API_KEY are required")
	}
	return a, nil
}

// loop leases and processes jobs until ctx ends; with once it stops after the first
// lease that returns a job or nothing.
func (a *agent) loop(ctx context.Context, once bool) {
	for ctx.Err() == nil {
		job, err := a.lease(ctx)
		switch {
		case err != nil:
			a.log.Error("lease failed", "err", err)
			a.sleep(ctx, a.idle)
		case job == nil:
			if once {
				return
			}
			a.sleep(ctx, a.idle)
		default:
			a.run(ctx, job)
			if once {
				return
			}
		}
	}
}

func runCmd(ctx context.Context, name string, args ...string) ([]byte, error) {
	return exec.CommandContext(ctx, name, args...).CombinedOutput()
}

func (a *agent) run(ctx context.Context, job *store.LeasedVideo) {
	log := a.log.With("video", job.ID, "attempt", job.Attempt)
	start := time.Now()
	t, err := a.transcribe(ctx, job)
	if err != nil {
		var perm permanentError
		permanent := errors.As(err, &perm)
		log.Warn("job failed", "err", err, "permanent", permanent)
		if ferr := a.post(context.WithoutCancel(ctx), "/internal/edge/jobs/"+job.ID+"/fail",
			map[string]any{"agent": a.name, "reason": trim(err.Error(), 300), "permanent": permanent}); ferr != nil {
			log.Error("report failure", "err", ferr) // the lease expires and the job comes back
		}
		return
	}
	if err := a.post(ctx, "/internal/edge/jobs/"+job.ID+"/transcript", map[string]any{"agent": a.name, "transcript": t}); err != nil {
		log.Error("upload transcript", "err", err)
		return
	}
	log.Info("transcribed", "words", len(t.Words), "secs", time.Since(start).Seconds())
}

func (a *agent) transcribe(ctx context.Context, job *store.LeasedVideo) (stt.Transcript, error) {
	if short, err := a.isShort(ctx, job.ID); err != nil {
		return stt.Transcript{}, err
	} else if short {
		return stt.Transcript{}, permanentError{"served as a YouTube Short"}
	}
	dir, err := os.MkdirTemp(a.tmpRoot, "solotube-"+job.ID+"-")
	if err != nil {
		return stt.Transcript{}, err
	}
	defer os.RemoveAll(dir) // never keep audio
	src := filepath.Join(dir, "src")
	out, err := a.exec(ctx, a.ytdlp, "--no-playlist", "--no-progress", "-q", "-f", "bestaudio",
		"-o", src+".%(ext)s", "--", job.ID)
	if err != nil {
		msg := string(out)
		if strings.Contains(msg, "Private video") || strings.Contains(msg, "Video unavailable") || strings.Contains(msg, "members-only") {
			return stt.Transcript{}, permanentError{"yt-dlp: " + trim(msg, 200)}
		}
		return stt.Transcript{}, fmt.Errorf("yt-dlp: %v: %s", err, trim(msg, 300))
	}
	matches, _ := filepath.Glob(src + ".*")
	if len(matches) == 0 {
		return stt.Transcript{}, errors.New("yt-dlp produced no file")
	}
	// 16 kHz mono Opus at 32 kbps: 40 minutes is ~10 MB, under Groq's 25 MB upload limit.
	audio := filepath.Join(dir, "audio.ogg")
	if out, err := a.exec(ctx, a.ffmpeg, "-nostdin", "-loglevel", "error", "-i", matches[0],
		"-vn", "-ac", "1", "-ar", "16000", "-c:a", "libopus", "-b:a", "32k", audio); err != nil {
		return stt.Transcript{}, fmt.Errorf("ffmpeg: %v: %s", err, trim(string(out), 300))
	}
	_ = os.Remove(matches[0])
	for try := 0; ; try++ {
		t, err := a.groq.TranscribeFile(ctx, audio, "")
		var rl *stt.RateLimitError
		if errors.As(err, &rl) && try < 3 && rl.RetryAfter < 10*time.Minute {
			a.log.Info("groq rate limited, waiting", "wait", rl.RetryAfter)
			a.sleep(ctx, rl.RetryAfter)
			continue
		}
		if err == nil && t.Language != "" && t.Language != "en" {
			return t, permanentError{"audio language is " + t.Language}
		}
		return t, err
	}
}

// isShort reports whether YouTube serves the video at /shorts/ (Shorts can be up to 3 min,
// so duration alone is not enough). A Short answers 200; a normal video redirects.
func (a *agent) isShort(ctx context.Context, id string) (bool, error) {
	req, _ := http.NewRequestWithContext(ctx, http.MethodHead, a.shortsURL+id, nil)
	c := &http.Client{Timeout: 20 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	resp, err := c.Do(req)
	if err != nil {
		return false, fmt.Errorf("shorts check: %w", err)
	}
	resp.Body.Close()
	return resp.StatusCode == http.StatusOK, nil
}

func (a *agent) lease(ctx context.Context) (*store.LeasedVideo, error) {
	resp, err := a.do(ctx, "/internal/edge/lease", map[string]string{"agent": a.name})
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusNoContent {
		return nil, nil
	}
	var job store.LeasedVideo
	if err := json.NewDecoder(resp.Body).Decode(&job); err != nil {
		return nil, err
	}
	return &job, nil
}

func (a *agent) post(ctx context.Context, path string, body any) error {
	resp, err := a.do(ctx, path, body)
	if err != nil {
		return err
	}
	resp.Body.Close()
	return nil
}

func (a *agent) do(ctx context.Context, path string, body any) (*http.Response, error) {
	b, err := json.Marshal(body)
	if err != nil {
		return nil, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, a.api+path, bytes.NewReader(b))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+a.token)
	req.Header.Set("Content-Type", "application/json")
	resp, err := a.http.Do(req)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode >= 300 {
		msg, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
		resp.Body.Close()
		return nil, fmt.Errorf("%s: HTTP %d: %s", path, resp.StatusCode, msg)
	}
	return resp, nil
}

func sleep(ctx context.Context, d time.Duration) {
	select {
	case <-ctx.Done():
	case <-time.After(d):
	}
}

func envOr(getenv func(string) string, k, def string) string {
	if v := getenv(k); v != "" {
		return v
	}
	return def
}

func trim(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n]
}
