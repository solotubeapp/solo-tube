package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

// fakeAPI is the Solo Tube API side of the edge protocol.
type fakeAPI struct {
	mu     sync.Mutex
	leases []func(w http.ResponseWriter) // served in order; then 204
	posts  []post
	failOn string // path suffix answered with HTTP 500
	auth   []string
}

type post struct {
	Path string
	Body map[string]any
}

func (f *fakeAPI) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.auth = append(f.auth, r.Header.Get("Authorization"))
	if r.URL.Path == "/internal/edge/lease" {
		if len(f.leases) == 0 {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		next := f.leases[0]
		f.leases = f.leases[1:]
		next(w)
		return
	}
	var body map[string]any
	_ = json.NewDecoder(r.Body).Decode(&body)
	f.posts = append(f.posts, post{r.URL.Path, body})
	if f.failOn != "" && strings.HasSuffix(r.URL.Path, f.failOn) {
		http.Error(w, "boom", http.StatusInternalServerError)
	}
}

func (f *fakeAPI) Posts() []post {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]post(nil), f.posts...)
}

func job(id string) func(w http.ResponseWriter) {
	return func(w http.ResponseWriter) {
		_ = json.NewEncoder(w).Encode(map[string]any{"id": id, "attempt": 1})
	}
}

// fakeShorts answers 200 for ids starting with "short" and redirects the rest.
func fakeShorts() *httptest.Server {
	return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodHead {
			w.WriteHeader(http.StatusMethodNotAllowed)
			return
		}
		if strings.HasPrefix(strings.TrimPrefix(r.URL.Path, "/shorts/"), "short") {
			return
		}
		http.Redirect(w, r, "/watch", http.StatusSeeOther)
	}))
}

// fakeGroq serves the queued responses in order, the last one repeatedly.
type fakeGroq struct {
	mu    sync.Mutex
	resps []func(w http.ResponseWriter)
	calls int
}

func (g *fakeGroq) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	g.mu.Lock()
	defer g.mu.Unlock()
	i := min(g.calls, len(g.resps)-1)
	g.calls++
	g.resps[i](w)
}

func groqOK(lang string) func(w http.ResponseWriter) {
	return func(w http.ResponseWriter) {
		fmt.Fprintf(w, `{"language":%q,"duration":2,"words":[{"word":"hi","start":0,"end":1}],"segments":[{"start":0,"end":1,"text":"hi"}]}`, lang)
	}
}

func groq429(after string) func(w http.ResponseWriter) {
	return func(w http.ResponseWriter) {
		w.Header().Set("Retry-After", after)
		w.WriteHeader(http.StatusTooManyRequests)
	}
}

// fakeTools stands in for yt-dlp and ffmpeg.
type fakeTools struct {
	mu        sync.Mutex
	ytOut     string // combined output
	ytErr     error
	noFile    bool
	ffmpegErr error
	ran       []string
}

func (f *fakeTools) run(_ context.Context, name string, args ...string) ([]byte, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.ran = append(f.ran, name)
	switch name {
	case "yt-dlp":
		if f.ytErr != nil {
			return []byte(f.ytOut), f.ytErr
		}
		if !f.noFile {
			out := strings.Replace(args[len(args)-3], "%(ext)s", "webm", 1)
			if err := os.WriteFile(out, []byte("audio"), 0o600); err != nil {
				return nil, err
			}
		}
		return []byte(f.ytOut), nil
	case "ffmpeg":
		if f.ffmpegErr != nil {
			return []byte("bad input"), f.ffmpegErr
		}
		return nil, os.WriteFile(args[len(args)-1], []byte("ogg"), 0o600)
	}
	return nil, fmt.Errorf("unexpected %s", name)
}

type rig struct {
	a      *agent
	api    *fakeAPI
	groq   *fakeGroq
	tools  *fakeTools
	sleeps []time.Duration
}

func newRig(t *testing.T) *rig {
	t.Helper()
	r := &rig{api: &fakeAPI{}, groq: &fakeGroq{resps: []func(http.ResponseWriter){groqOK("en")}}, tools: &fakeTools{}}
	apiSrv := httptest.NewServer(r.api)
	groqSrv := httptest.NewServer(r.groq)
	shorts := fakeShorts()
	t.Cleanup(func() { apiSrv.Close(); groqSrv.Close(); shorts.Close() })
	env := map[string]string{"SOLOTUBE_API": apiSrv.URL + "/", "EDGE_TOKEN": "tok", "GROQ_API_KEY": "gk", "EDGE_NAME": "box"}
	a, err := newAgent(func(k string) string { return env[k] }, slog.New(slog.NewTextHandler(io.Discard, nil)))
	if err != nil {
		t.Fatal(err)
	}
	a.groq.BaseURL = groqSrv.URL
	a.shortsURL = shorts.URL + "/shorts/"
	a.tmpRoot = t.TempDir()
	a.exec = r.tools.run
	a.sleep = func(_ context.Context, d time.Duration) { r.sleeps = append(r.sleeps, d) }
	r.a = a
	return r
}

func TestNewAgentDefaults(t *testing.T) {
	env := map[string]string{"SOLOTUBE_API": "http://x//", "EDGE_TOKEN": "t", "GROQ_API_KEY": "k"}
	a, err := newAgent(func(k string) string { return env[k] }, slog.Default())
	if err != nil {
		t.Fatal(err)
	}
	host, _ := os.Hostname()
	if a.api != "http://x" || a.name != host || a.ytdlp != "yt-dlp" || a.ffmpeg != "ffmpeg" || a.idle != 30*time.Second {
		t.Fatalf("defaults: %+v", a)
	}
	env["YTDLP"], env["FFMPEG"] = "/opt/yt", "/opt/ff"
	a, _ = newAgent(func(k string) string { return env[k] }, slog.Default())
	if a.ytdlp != "/opt/yt" || a.ffmpeg != "/opt/ff" {
		t.Fatalf("overrides: %s %s", a.ytdlp, a.ffmpeg)
	}
	for _, missing := range []string{"SOLOTUBE_API", "EDGE_TOKEN", "GROQ_API_KEY"} {
		e := map[string]string{"SOLOTUBE_API": "http://x", "EDGE_TOKEN": "t", "GROQ_API_KEY": "k"}
		delete(e, missing)
		if _, err := newAgent(func(k string) string { return e[k] }, slog.Default()); err == nil {
			t.Fatalf("no error without %s", missing)
		}
	}
}

func TestMainAndRun(t *testing.T) {
	// Missing config: exit code 2, through main.
	for _, k := range []string{"SOLOTUBE_API", "EDGE_TOKEN", "GROQ_API_KEY"} {
		t.Setenv(k, "")
	}
	var code int
	exit = func(c int) { code = c }
	defer func() { exit = os.Exit }()
	main()
	if code != 2 {
		t.Fatalf("main exit = %d, want 2", code)
	}

	// -once with an empty queue returns 0 after one lease.
	api := &fakeAPI{}
	srv := httptest.NewServer(api)
	defer srv.Close()
	env := map[string]string{"SOLOTUBE_API": srv.URL, "EDGE_TOKEN": "tok", "GROQ_API_KEY": "k"}
	if c := run(context.Background(), []string{"-once"}, func(k string) string { return env[k] }); c != 0 {
		t.Fatalf("run -once = %d", c)
	}
	if len(api.auth) != 1 || api.auth[0] != "Bearer tok" {
		t.Fatalf("lease calls: %v", api.auth)
	}
	// Without -once it runs until the context ends.
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if c := run(ctx, nil, func(k string) string { return env[k] }); c != 0 {
		t.Fatalf("run = %d", c)
	}
}

func TestLoopOnceProcessesOneJob(t *testing.T) {
	r := newRig(t)
	r.api.leases = []func(http.ResponseWriter){job("vid1"), job("vid2")}
	r.a.loop(context.Background(), true)
	p := r.api.Posts()
	if len(p) != 1 || p[0].Path != "/internal/edge/jobs/vid1/transcript" || p[0].Body["agent"] != "box" {
		t.Fatalf("posts: %+v", p)
	}
	tr := p[0].Body["transcript"].(map[string]any)
	if tr["language"] != "en" {
		t.Fatalf("transcript: %+v", tr)
	}
	if entries, _ := os.ReadDir(r.a.tmpRoot); len(entries) != 0 {
		t.Fatalf("audio left behind: %v", entries)
	}
	if strings.Join(r.tools.ran, ",") != "yt-dlp,ffmpeg" {
		t.Fatalf("ran: %v", r.tools.ran)
	}
}

func TestLoopKeepsGoingUntilCancelled(t *testing.T) {
	r := newRig(t)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	r.api.leases = []func(http.ResponseWriter){
		func(w http.ResponseWriter) { http.Error(w, "down", http.StatusBadGateway) }, // lease error
		job("vid1"), // a job
		// then 204: idle
	}
	n := 0
	r.a.sleep = func(_ context.Context, d time.Duration) {
		r.sleeps = append(r.sleeps, d)
		if n++; n == 2 {
			cancel()
		}
	}
	r.a.idle = time.Second
	r.a.loop(ctx, false)
	if len(r.sleeps) != 2 || r.sleeps[0] != time.Second {
		t.Fatalf("sleeps: %v", r.sleeps)
	}
	if p := r.api.Posts(); len(p) != 1 || !strings.HasSuffix(p[0].Path, "/transcript") {
		t.Fatalf("posts: %+v", p)
	}
}

func TestLoopOnceEmptyQueue(t *testing.T) {
	r := newRig(t)
	r.a.loop(context.Background(), true)
	if len(r.api.Posts()) != 0 || len(r.sleeps) != 0 {
		t.Fatalf("posts %v sleeps %v", r.api.Posts(), r.sleeps)
	}
}

func failure(t *testing.T, r *rig) (reason string, permanent bool) {
	t.Helper()
	r.api.leases = []func(http.ResponseWriter){job("vid1")}
	r.a.loop(context.Background(), true)
	p := r.api.Posts()
	if len(p) != 1 || p[0].Path != "/internal/edge/jobs/vid1/fail" {
		t.Fatalf("posts: %+v", p)
	}
	return p[0].Body["reason"].(string), p[0].Body["permanent"].(bool)
}

func TestTranscribeFailures(t *testing.T) {
	cases := []struct {
		name      string
		setup     func(r *rig)
		reason    string
		permanent bool
	}{
		{"short", func(r *rig) { r.api.leases = nil; r.a.shortsURL += "short-" }, "served as a YouTube Short", true},
		{"shorts check down", func(r *rig) { r.a.shortsURL = "http://127.0.0.1:1/shorts/" }, "shorts check", false},
		{"temp dir", func(r *rig) { r.a.tmpRoot = filepath.Join(r.a.tmpRoot, "missing") }, "missing", false},
		{"private", func(r *rig) { r.tools.ytErr, r.tools.ytOut = errors.New("exit 1"), "ERROR: Private video" }, "yt-dlp: ERROR: Private video", true},
		{"unavailable", func(r *rig) { r.tools.ytErr, r.tools.ytOut = errors.New("exit 1"), "Video unavailable" }, "yt-dlp: Video unavailable", true},
		{"members", func(r *rig) { r.tools.ytErr, r.tools.ytOut = errors.New("exit 1"), "members-only content" }, "yt-dlp: members-only", true},
		{"yt-dlp other", func(r *rig) { r.tools.ytErr, r.tools.ytOut = errors.New("exit 1"), "HTTP Error 403" }, "yt-dlp: exit 1: HTTP Error 403", false},
		{"no file", func(r *rig) { r.tools.noFile = true }, "yt-dlp produced no file", false},
		{"ffmpeg", func(r *rig) { r.tools.ffmpegErr = errors.New("exit 1") }, "ffmpeg: exit 1: bad input", false},
		{"language", func(r *rig) { r.groq.resps = []func(http.ResponseWriter){groqOK("vi")} }, "audio language is vi", true},
		{"groq error", func(r *rig) {
			r.groq.resps = []func(http.ResponseWriter){func(w http.ResponseWriter) { http.Error(w, "x", http.StatusBadRequest) }}
		}, "groq transcription: HTTP 400", false},
		{"rate limit too long", func(r *rig) { r.groq.resps = []func(http.ResponseWriter){groq429("3600")} }, "groq rate limited", false},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			r := newRig(t)
			c.setup(r)
			reason, perm := failure(t, r)
			if !strings.Contains(reason, c.reason) || perm != c.permanent {
				t.Fatalf("reason %q permanent %v; want %q in it, %v", reason, perm, c.reason, c.permanent)
			}
		})
	}
}

func TestLongReasonIsTrimmed(t *testing.T) {
	r := newRig(t)
	r.tools.ytErr, r.tools.ytOut = errors.New("exit 1"), strings.Repeat("x", 1000)
	reason, _ := failure(t, r)
	if len(reason) != 300 {
		t.Fatalf("reason length %d", len(reason))
	}
}

func TestGroqRateLimitRetries(t *testing.T) {
	r := newRig(t)
	r.groq.resps = []func(http.ResponseWriter){groq429("2"), groq429("0"), groqOK("en")}
	r.api.leases = []func(http.ResponseWriter){job("vid1")}
	r.a.loop(context.Background(), true)
	if len(r.sleeps) != 2 || r.sleeps[0] != 2*time.Second || r.sleeps[1] != time.Minute {
		t.Fatalf("sleeps: %v", r.sleeps)
	}
	if p := r.api.Posts(); len(p) != 1 || !strings.HasSuffix(p[0].Path, "/transcript") {
		t.Fatalf("posts: %+v", p)
	}
	// Three retries at most: the fourth 429 is reported as a failure.
	r = newRig(t)
	r.groq.resps = []func(http.ResponseWriter){groq429("1")}
	reason, perm := failure(t, r)
	if len(r.sleeps) != 3 || !strings.HasPrefix(reason, "groq rate limited") || perm {
		t.Fatalf("sleeps %v reason %q perm %v", r.sleeps, reason, perm)
	}
}

func TestReportFailures(t *testing.T) {
	// The fail report itself fails: logged, nothing else happens.
	r := newRig(t)
	r.tools.noFile = true
	r.api.failOn = "/fail"
	reason, _ := failure(t, r)
	if reason != "yt-dlp produced no file" {
		t.Fatalf("reason %q", reason)
	}
	// The transcript upload fails.
	r = newRig(t)
	r.api.failOn = "/transcript"
	r.api.leases = []func(http.ResponseWriter){job("vid1")}
	r.a.loop(context.Background(), true)
	if p := r.api.Posts(); len(p) != 1 || !strings.HasSuffix(p[0].Path, "/transcript") {
		t.Fatalf("posts: %+v", p)
	}
}

func TestLeaseErrors(t *testing.T) {
	r := newRig(t)
	r.api.leases = []func(http.ResponseWriter){func(w http.ResponseWriter) { io.WriteString(w, "{not json") }}
	if _, err := r.a.lease(context.Background()); err == nil {
		t.Fatal("bad JSON: no error")
	}
	r.api.leases = []func(http.ResponseWriter){func(w http.ResponseWriter) { http.Error(w, "nope", http.StatusUnauthorized) }}
	if _, err := r.a.lease(context.Background()); err == nil || !strings.Contains(err.Error(), "HTTP 401: nope") {
		t.Fatalf("401: %v", err)
	}
}

func TestDoErrors(t *testing.T) {
	r := newRig(t)
	if _, err := r.a.do(context.Background(), "/x", make(chan int)); err == nil {
		t.Fatal("unmarshalable body: no error")
	}
	r.a.api = "http://bad host"
	if _, err := r.a.do(context.Background(), "/x", nil); err == nil {
		t.Fatal("bad URL: no error")
	}
	r.a.api = "http://127.0.0.1:1"
	if err := r.a.post(context.Background(), "/x", nil); err == nil {
		t.Fatal("refused: no error")
	}
}

func TestSleepAndRunCmd(t *testing.T) {
	start := time.Now()
	sleep(context.Background(), 10*time.Millisecond)
	if time.Since(start) < 10*time.Millisecond {
		t.Fatal("sleep returned early")
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	start = time.Now()
	sleep(ctx, time.Hour)
	if time.Since(start) > time.Second {
		t.Fatal("sleep ignored the context")
	}
	out, err := runCmd(context.Background(), "sh", "-c", "echo hi; echo err >&2")
	if err != nil || string(out) != "hi\nerr\n" {
		t.Fatalf("runCmd: %q %v", out, err)
	}
	if _, err := runCmd(context.Background(), filepath.Join(t.TempDir(), "nope")); err == nil {
		t.Fatal("missing binary: no error")
	}
	if (permanentError{"x"}).Error() != "x" {
		t.Fatal("permanentError")
	}
}
