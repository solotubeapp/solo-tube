package stt

import (
	"context"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// fakeGroq checks the multipart request and answers with the handler's status and body.
func fakeGroq(t *testing.T, status int, header map[string]string, body string) (*Groq, *http.Request, *map[string][]string) {
	t.Helper()
	got := &http.Request{}
	fields := map[string][]string{}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		*got = *r.Clone(context.Background())
		if err := r.ParseMultipartForm(1 << 20); err != nil {
			t.Errorf("multipart: %v", err)
		}
		for k, v := range r.MultipartForm.Value {
			fields[k] = v
		}
		if f, h, err := r.FormFile("file"); err != nil || h.Filename != "a.m4a" {
			t.Errorf("file: %v", err)
		} else {
			b, _ := io.ReadAll(f)
			fields["file"] = []string{string(b)}
		}
		for k, v := range header {
			w.Header().Set(k, v)
		}
		w.WriteHeader(status)
		io.WriteString(w, body)
	}))
	t.Cleanup(srv.Close)
	g := NewGroq("sk-test")
	g.BaseURL = srv.URL
	return g, got, &fields
}

func audio(t *testing.T) string {
	p := filepath.Join(t.TempDir(), "a.m4a")
	if err := os.WriteFile(p, []byte("AUDIO"), 0o600); err != nil {
		t.Fatal(err)
	}
	return p
}

func TestTranscribeFile(t *testing.T) {
	g, req, fields := fakeGroq(t, 200, nil, `{"language":"English","duration":4.5,
		"words":[{"word":" Hello","start":0.1,"end":0.4},{"word":"there ","start":0.5,"end":0.9}],
		"segments":[{"start":0,"end":1,"text":" Hello there ","avg_logprob":-0.2,"no_speech_prob":0.01}]}`)
	tr, err := g.TranscribeFile(context.Background(), audio(t), "Names: Hanoi")
	if err != nil {
		t.Fatal(err)
	}
	if tr.Model != Model || tr.Language != "en" || tr.Duration != 4.5 || len(tr.Words) != 2 || tr.Words[0].W != "Hello" ||
		tr.Words[1].E != 0.9 || len(tr.Segments) != 1 || tr.Segments[0].Text != "Hello there" || tr.Segments[0].AvgLogprob != -0.2 {
		t.Fatalf("transcript: %+v", tr)
	}
	f := *fields
	if req.Header.Get("Authorization") != "Bearer sk-test" || req.URL.Path != "/audio/transcriptions" ||
		f["model"][0] != "whisper-large-v3" || f["response_format"][0] != "verbose_json" || f["language"][0] != "en" ||
		f["temperature"][0] != "0" || f["prompt"][0] != "Names: Hanoi" || strings.Join(f["timestamp_granularities[]"], ",") != "word,segment" ||
		f["file"][0] != "AUDIO" {
		t.Fatalf("request: %v %v", req.Header, f)
	}
	// No prompt: the field is left out.
	g, _, fields = fakeGroq(t, 200, nil, `{}`)
	if _, err := g.TranscribeFile(context.Background(), audio(t), ""); err != nil {
		t.Fatal(err)
	}
	if _, ok := (*fields)["prompt"]; ok {
		t.Fatal("empty prompt sent")
	}
}

func TestTranscribeFileErrors(t *testing.T) {
	ctx := context.Background()
	var rl *RateLimitError
	g, _, _ := fakeGroq(t, 429, map[string]string{"Retry-After": "7"}, `slow down`)
	if _, err := g.TranscribeFile(ctx, audio(t), ""); !errors.As(err, &rl) || rl.RetryAfter != 7*time.Second || !strings.Contains(err.Error(), "7s") {
		t.Fatalf("429: %v", err)
	}
	g, _, _ = fakeGroq(t, 429, nil, ``)
	if _, err := g.TranscribeFile(ctx, audio(t), ""); !errors.As(err, &rl) || rl.RetryAfter != time.Minute {
		t.Fatalf("429 without Retry-After: %v", err)
	}
	g, _, _ = fakeGroq(t, 500, nil, strings.Repeat("e", 400))
	if _, err := g.TranscribeFile(ctx, audio(t), ""); err == nil || !strings.Contains(err.Error(), "HTTP 500") || !strings.HasSuffix(err.Error(), "…") {
		t.Fatalf("500: %v", err)
	}
	g, _, _ = fakeGroq(t, 200, nil, `not json`)
	if _, err := g.TranscribeFile(ctx, audio(t), ""); err == nil || !strings.Contains(err.Error(), "decode groq response") {
		t.Fatalf("bad json: %v", err)
	}
	if _, err := g.TranscribeFile(ctx, filepath.Join(t.TempDir(), "missing.m4a"), ""); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("missing file: %v", err)
	}
	// A directory opens but cannot be read.
	if _, err := g.TranscribeFile(ctx, t.TempDir(), ""); err == nil {
		t.Fatal("directory accepted")
	}
	bad := NewGroq("k")
	bad.BaseURL = "http://bad host"
	if _, err := bad.TranscribeFile(ctx, audio(t), ""); err == nil {
		t.Fatal("bad URL accepted")
	}
	bad.BaseURL = "http://127.0.0.1:1"
	if _, err := bad.TranscribeFile(ctx, audio(t), ""); err == nil {
		t.Fatal("unreachable server accepted")
	}
}

func TestTranscriptAppend(t *testing.T) {
	a := FromGroq(GroqVerbose{Language: "en", Duration: 10}, 0)
	var v GroqVerbose
	v.Duration = 5
	v.Words = append(v.Words, struct {
		Word  string  `json:"word"`
		Start float64 `json:"start"`
		End   float64 `json:"end"`
	}{"hi", 1, 2})
	b := FromGroq(v, 10)
	a.Append(b)
	a.Append(Transcript{})
	if a.Duration != 15 || len(a.Words) != 1 || a.Words[0].S != 11 || a.Language != "en" {
		t.Fatalf("append: %+v", a)
	}
	if normLang("French") != "french" || truncate("abc", 5) != "abc" {
		t.Fatal("helpers")
	}
}

// The connection drops in the middle of the answer.
func TestTranscribeFileCutAnswer(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Length", "1000")
		w.WriteHeader(200)
		io.WriteString(w, `{"language":`)
	}))
	defer srv.Close()
	g := NewGroq("k")
	g.BaseURL = srv.URL
	if _, err := g.TranscribeFile(context.Background(), audio(t), ""); !errors.Is(err, io.ErrUnexpectedEOF) {
		t.Fatalf("cut answer: %v", err)
	}
}
