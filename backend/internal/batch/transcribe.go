package batch

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"math"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/stt"
)

// Silence is a quiet stretch found by ffmpeg silencedetect (seconds).
type Silence struct{ Start, End float64 }

// Span is one audio chunk sent to Whisper.
type Span struct{ Start, End float64 }

// Len is the span's length in seconds.
func (s Span) Len() float64 { return s.End - s.Start }

// Media fetches and prepares audio. ExecMedia is the real one (yt-dlp + ffmpeg).
type Media interface {
	// IsShort reports whether YouTube serves the id as a Short.
	IsShort(ctx context.Context, id string) (bool, error)
	// Fetch downloads the best audio stream of a video into dir and returns its path.
	Fetch(ctx context.Context, id, dir string) (string, error)
	// Encode re-encodes to 16 kHz mono (small upload, what Whisper uses anyway).
	Encode(ctx context.Context, src, dst string) error
	// Probe returns the duration and the silences of an audio file.
	Probe(ctx context.Context, path string) (float64, []Silence, error)
	// Cut writes exactly [start, start+dur) of src to dst.
	Cut(ctx context.Context, src, dst string, start, dur float64) error
}

// STT is the transcription client (stt.Groq).
type STT interface {
	Transcribe(ctx context.Context, path, prompt string) (stt.Transcript, stt.Limits, error)
}

// PermanentError marks a video that will never work (private, Short, members-only ...).
type PermanentError struct{ Msg string }

func (e PermanentError) Error() string { return e.Msg }

// ExecMedia runs yt-dlp and ffmpeg.
type ExecMedia struct {
	YtDlp, FFmpeg string
	HTTP          *http.Client
}

// IsShort: a Short answers 200 at /shorts/<id>; a normal video redirects.
func (m ExecMedia) IsShort(ctx context.Context, id string) (bool, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodHead, "https://www.youtube.com/shorts/"+id, nil)
	if err != nil {
		return false, err
	}
	c := m.HTTP
	if c == nil {
		c = &http.Client{Timeout: 20 * time.Second}
	}
	cc := *c
	cc.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	resp, err := cc.Do(req)
	if err != nil {
		return false, fmt.Errorf("shorts check: %w", err)
	}
	resp.Body.Close()
	return resp.StatusCode == http.StatusOK, nil
}

// permanentYtDlp: yt-dlp messages that mean the video will never be fetchable.
var permanentYtDlp = []string{"Private video", "Video unavailable", "members-only", "This live event",
	"age-restricted", "Sign in to confirm your age", "has been removed", "not available in your country"}

// Fetch downloads audio only; Opus/WebM first (small), anything else as fallback.
func (m ExecMedia) Fetch(ctx context.Context, id, dir string) (string, error) {
	src := filepath.Join(dir, "src")
	args := []string{"--no-playlist", "--no-progress", "--no-warnings", "-q", "--no-cache-dir",
		"-f", "bestaudio[ext=webm]/bestaudio/best", "-o", src + ".%(ext)s"}
	if m.FFmpeg != "" {
		args = append(args, "--ffmpeg-location", m.FFmpeg)
	}
	args = append(args, "--", id)
	out, err := exec.CommandContext(ctx, m.YtDlp, args...).CombinedOutput()
	if err != nil {
		msg := string(out)
		for _, p := range permanentYtDlp {
			if strings.Contains(msg, p) {
				return "", PermanentError{"yt-dlp: " + trimTo(msg, 200)}
			}
		}
		return "", fmt.Errorf("yt-dlp: %v: %s", err, trimTo(msg, 300))
	}
	matches, _ := filepath.Glob(src + ".*")
	for _, f := range matches {
		if !strings.HasSuffix(f, ".part") && !strings.HasSuffix(f, ".ytdl") {
			return f, nil
		}
	}
	return "", errors.New("yt-dlp produced no file")
}

// Encode makes 16 kHz mono Opus at 32 kbps (40 minutes is about 10 MB).
func (m ExecMedia) Encode(ctx context.Context, src, dst string) error {
	out, err := exec.CommandContext(ctx, m.FFmpeg, "-nostdin", "-y", "-loglevel", "error", "-i", src,
		"-vn", "-ac", "1", "-ar", "16000", "-c:a", "libopus", "-b:a", "32k", dst).CombinedOutput()
	if err != nil {
		return fmt.Errorf("ffmpeg encode: %v: %s", err, trimTo(string(out), 300))
	}
	return nil
}

var (
	reDur      = regexp.MustCompile(`Duration: (\d+):(\d+):(\d+(?:\.\d+)?)`)
	reSilStart = regexp.MustCompile(`silence_start: (-?\d+(?:\.\d+)?)`)
	reSilEnd   = regexp.MustCompile(`silence_end: (-?\d+(?:\.\d+)?)`)
)

// Probe runs silencedetect once and reads the duration from the same output.
func (m ExecMedia) Probe(ctx context.Context, path string) (float64, []Silence, error) {
	cmd := exec.CommandContext(ctx, m.FFmpeg, "-nostdin", "-hide_banner", "-i", path,
		"-af", "silencedetect=noise=-35dB:d=0.3", "-f", "null", "-")
	out, err := cmd.CombinedOutput()
	if err != nil {
		return 0, nil, fmt.Errorf("ffmpeg probe: %v: %s", err, trimTo(string(out), 300))
	}
	return parseProbe(string(out))
}

func parseProbe(out string) (float64, []Silence, error) {
	var dur float64
	var sil []Silence
	open := -1.0
	sc := bufio.NewScanner(strings.NewReader(out))
	sc.Buffer(make([]byte, 64*1024), 1<<20)
	for sc.Scan() {
		line := sc.Text()
		if m := reDur.FindStringSubmatch(line); m != nil && dur == 0 {
			h, _ := strconv.ParseFloat(m[1], 64)
			mi, _ := strconv.ParseFloat(m[2], 64)
			s, _ := strconv.ParseFloat(m[3], 64)
			dur = h*3600 + mi*60 + s
		}
		if m := reSilStart.FindStringSubmatch(line); m != nil {
			open, _ = strconv.ParseFloat(m[1], 64)
			open = math.Max(0, open)
		}
		if m := reSilEnd.FindStringSubmatch(line); m != nil && open >= 0 {
			end, _ := strconv.ParseFloat(m[1], 64)
			sil = append(sil, Silence{open, end})
			open = -1
		}
	}
	if dur <= 0 {
		return 0, nil, errors.New("ffmpeg probe: no duration in output")
	}
	return dur, sil, nil
}

// Cut re-encodes a time range. Stream copy would snap the start back to an Ogg page
// (up to 1 s early), shifting every subtitle of the chunk; decoding is exact.
func (m ExecMedia) Cut(ctx context.Context, src, dst string, start, dur float64) error {
	out, err := exec.CommandContext(ctx, m.FFmpeg, "-nostdin", "-y", "-loglevel", "error",
		"-ss", strconv.FormatFloat(start, 'f', 3, 64), "-i", src, "-t", strconv.FormatFloat(dur, 'f', 3, 64),
		"-vn", "-ac", "1", "-ar", "16000", "-c:a", "libopus", "-b:a", "32k", dst).CombinedOutput()
	if err != nil {
		return fmt.Errorf("ffmpeg cut: %v: %s", err, trimTo(string(out), 300))
	}
	return nil
}

// PlanChunks splits total seconds into chunks of about target seconds, cutting in the
// middle of a silence near each target so no word is split. A chunk is never longer
// than maxLen and never shorter than minTail (30 s, a quarter of target for small
// targets) unless the audio is; without a
// silence in reach the cut falls exactly on the target.
func PlanChunks(total float64, silences []Silence, target, maxLen float64) []Span {
	minTail := math.Min(30, target/4)
	var spans []Span
	pos := 0.0
	for total-pos > maxLen {
		want := pos + target
		lo, hi := pos+target*0.6, math.Min(pos+maxLen, total-minTail)
		if total-pos <= maxLen+minTail {
			// Last two chunks: split the rest near its middle instead.
			want = pos + (total-pos)/2
			lo, hi = pos+minTail, total-minTail
		}
		best, bestDist := -1.0, math.Inf(1)
		for _, s := range silences {
			mid := (s.Start + s.End) / 2
			if mid <= lo || mid >= hi {
				continue
			}
			if d := math.Abs(mid - want); d < bestDist {
				best, bestDist = mid, d
			}
		}
		if best < 0 {
			best = want
		}
		spans = append(spans, Span{pos, best})
		pos = best
	}
	return append(spans, Span{pos, total})
}

// shift moves a chunk's timestamps to its place in the whole video.
func shift(t stt.Transcript, by float64) stt.Transcript {
	for i := range t.Words {
		t.Words[i].S += by
		t.Words[i].E += by
	}
	for i := range t.Segments {
		t.Segments[i].S += by
		t.Segments[i].E += by
	}
	return t
}

func trimTo(s string, n int) string {
	s = strings.TrimSpace(s)
	if len(s) <= n {
		return s
	}
	return s[:n]
}

// fileSize returns the size of path in bytes (0 if missing).
func fileSize(path string) int64 {
	fi, err := os.Stat(path)
	if err != nil {
		return 0
	}
	return fi.Size()
}
