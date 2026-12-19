package batch

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/solotubeapp/solo-tube/backend/internal/segment"
	"github.com/solotubeapp/solo-tube/backend/internal/stt"
)

// CaptionModel names transcripts taken from the creator's own English captions.
const CaptionModel = "youtube-creator-captions"

// ErrNoCaptions: the video has no creator-made English caption track. It then goes to
// Whisper like any other video.
var ErrNoCaptions = errors.New("no creator English captions")

// Captions fetches a video's creator-made English captions (never YouTube's
// auto-generated ones) as a transcript.
type Captions interface {
	Captions(ctx context.Context, id, dir string) (stt.Transcript, error)
}

// captionLangs are tried in this order. yt-dlp is asked for every English creator
// track ("en.*" also matches named tracks such as en-abc123); auto captions are never
// written (--no-write-auto-subs).
var captionLangs = []string{"en", "en-US", "en-GB", "en-CA", "en-AU", "en-IE", "en-NZ", "en-IN"}

// Captions downloads the creator's English captions with yt-dlp (json3 format) and
// turns them into a transcript.
func (m ExecMedia) Captions(ctx context.Context, id, dir string) (stt.Transcript, error) {
	base := filepath.Join(dir, "cap")
	args := []string{"--no-playlist", "--no-progress", "--no-warnings", "-q", "--no-cache-dir",
		"--skip-download", "--write-subs", "--no-write-auto-subs", "--sub-format", "json3",
		"--sub-langs", "en.*", "-o", base + ".%(ext)s", "--", id}
	out, err := exec.CommandContext(ctx, m.YtDlp, args...).CombinedOutput()
	if err != nil {
		msg := string(out)
		for _, p := range permanentYtDlp {
			if strings.Contains(msg, p) {
				return stt.Transcript{}, PermanentError{"yt-dlp: " + trimTo(msg, 200)}
			}
		}
		return stt.Transcript{}, fmt.Errorf("yt-dlp captions: %v: %s", err, trimTo(msg, 300))
	}
	// Plain language codes first (en, en-US ...), then named creator tracks (en-xyz).
	files := make([]string, 0, 4)
	for _, lang := range captionLangs {
		files = append(files, base+"."+lang+".json3")
	}
	named, _ := filepath.Glob(base + ".en*.json3")
	files = append(files, named...)
	seen := map[string]bool{}
	for _, f := range files {
		if seen[f] {
			continue
		}
		seen[f] = true
		raw, err := os.ReadFile(f)
		if err != nil {
			continue
		}
		tr, err := ParseJSON3(raw)
		if errors.Is(err, ErrNoCaptions) {
			continue // only tags: try the next track
		}
		if err != nil {
			return stt.Transcript{}, fmt.Errorf("captions %s: %w", filepath.Base(f), err)
		}
		return tr, nil
	}
	return stt.Transcript{}, ErrNoCaptions
}

var (
	// Sound tags: [Music], (LAUGHTER), [upbeat music playing], ♪. Brackets with other
	// words ("[the company]") are editorial and stay.
	reCapTag = regexp.MustCompile(`(?i)[\[(][^\])]*\b(music|applause|laugh\w*|cheer\w*|inaudible|silence|sighs?|gasps?|chuckl\w*|clap\w*|static|noise|beeps?|bleep\w*|indistinct|crosstalk|grunts?|groans?|whistl\w*|sound\w*|sfx|intro|outro)\b[^\])]*[\])]|♪+|♫+`)
	// Speaker change marks: ">>" anywhere, "- " at the start of a caption line.
	reCapSpeaker = regexp.MustCompile(`>>+|(^|\n)\s*-\s+`)
)

// cleanCaption drops sound tags ([Music], (laughs), ♪), speaker marks (>>, "- ") and
// line breaks from one caption event.
func cleanCaption(s string) string {
	s = strings.ReplaceAll(s, "\ufeff", "") // some files start with a byte order mark
	s = reCapTag.ReplaceAllString(s, " ")
	s = reCapSpeaker.ReplaceAllString(s, "$1")
	s = strings.ReplaceAll(s, "\n", " ")
	return strings.Join(strings.Fields(s), " ")
}

// ParseJSON3 turns YouTube json3 captions into a transcript. Each caption event becomes
// a segment; word times are spread over the event by length (creator captions have no
// word timing), or anchored at the event's own segment offsets when it has several.
func ParseJSON3(raw []byte) (stt.Transcript, error) {
	var doc struct {
		Events []struct {
			Start int64 `json:"tStartMs"`
			Dur   int64 `json:"dDurationMs"`
			Segs  []struct {
				Text   string `json:"utf8"`
				Offset int64  `json:"tOffsetMs"`
			} `json:"segs"`
		} `json:"events"`
	}
	if err := json.Unmarshal(raw, &doc); err != nil {
		return stt.Transcript{}, err
	}
	type piece struct {
		text       string
		start, end float64
	}
	type event struct {
		start, end float64
		pieces     []piece
	}
	var evs []event
	for _, e := range doc.Events {
		if len(e.Segs) == 0 || e.Dur <= 0 {
			continue
		}
		ev := event{start: float64(e.Start) / 1000, end: float64(e.Start+e.Dur) / 1000}
		for i, sg := range e.Segs {
			t := cleanCaption(sg.Text)
			if t == "" {
				continue
			}
			ps := ev.start + float64(sg.Offset)/1000
			pe := ev.end
			if i+1 < len(e.Segs) {
				pe = ev.start + float64(e.Segs[i+1].Offset)/1000
			}
			ev.pieces = append(ev.pieces, piece{t, ps, math.Max(ps, pe)})
		}
		if len(ev.pieces) > 0 {
			evs = append(evs, ev)
		}
	}
	// Events may overlap (roll-up captions): each ends where the next starts.
	for i := range evs {
		if i+1 < len(evs) && evs[i+1].start < evs[i].end {
			evs[i].end = math.Max(evs[i].start+0.2, evs[i+1].start)
		}
	}
	tr := stt.Transcript{Model: CaptionModel, Language: "en"}
	for _, ev := range evs {
		var texts []string
		for pi, p := range ev.pieces {
			end := math.Min(p.end, ev.end)
			if pi == len(ev.pieces)-1 {
				end = ev.end
			}
			start := math.Min(p.start, end)
			words := strings.Fields(p.text)
			total := 0
			for _, w := range words {
				total += len(w) + 1
			}
			at := start
			for _, w := range words {
				d := (end - start) * float64(len(w)+1) / float64(total)
				tr.Words = append(tr.Words, segment.Word{W: w, S: round3(at), E: round3(at + d)})
				at += d
			}
			texts = append(texts, p.text)
		}
		tr.Segments = append(tr.Segments, segment.Segment{Text: strings.Join(texts, " "), S: round3(ev.start), E: round3(ev.end)})
	}
	if len(tr.Words) == 0 {
		return tr, ErrNoCaptions
	}
	tr.Duration = tr.Segments[len(tr.Segments)-1].E
	return tr, nil
}

func round3(x float64) float64 { return math.Round(x*1000) / 1000 }
