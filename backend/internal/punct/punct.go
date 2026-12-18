// Package punct restores punctuation and capitalisation in stretches of a speech
// transcript that have none. Whisper sometimes returns long runs of lowercase words
// with no punctuation (fast, casual speech); the cue cutter relies on punctuation to
// split at natural points, so those runs became cues cut mid-phrase. Only the
// punctuation and letter case may change: a result whose words differ from the
// input is rejected and the original text is kept.
package punct

import (
	"context"
	"fmt"
	"regexp"
	"strings"

	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/segment"
)

const (
	// bareRun is how many words in a row without any punctuation mark a stretch
	// as needing restoration. Normal speech has a comma or full stop far sooner.
	bareRun = 25
	// groupWords bounds one request: enough context for good sentence breaks.
	groupWords = 220
)

var rePunct = regexp.MustCompile(`[.,!?;:]$`)

// longestBareRun returns the longest run of words without trailing punctuation.
func longestBareRun(text string) int {
	best, cur := 0, 0
	for _, w := range strings.Fields(text) {
		if rePunct.MatchString(w) {
			cur = 0
			continue
		}
		cur++
		if cur > best {
			best = cur
		}
	}
	return best
}

// Needs reports whether any stretch of the transcript lacks punctuation.
func Needs(segs []segment.Segment) bool {
	var b strings.Builder
	for _, s := range segs {
		b.WriteString(s.Text)
		b.WriteByte(' ')
	}
	return longestBareRun(b.String()) >= bareRun
}

const system = `You restore punctuation and capitalisation in an English speech transcript.
Rules:
- Output exactly the same words in exactly the same order. Never add, remove, reorder, correct or translate a word, not even fillers ("uh", "like", "you know") or repeated words.
- Only add punctuation marks (. , ? ! ; : and apostrophes already present stay) and fix capital letters (sentence starts, "I", names, brands, acronyms like IP69, US).
- Mark sentence ends with . ? or !, and put commas where a speaker pauses or a clause ends, as in professional subtitles.
- Output only the restored text, nothing else.`

// Stats counts what Restore did.
type Stats struct {
	Usage              llm.Usage
	Restored, Rejected int // groups re-punctuated / kept because the model rewrote words
}

// Restore returns segments where every group containing a bare stretch has been
// re-punctuated by the model. Groups that already have punctuation, or whose
// restored words don't match, are kept as they were.
func Restore(ctx context.Context, client llm.Client, model string, segs []segment.Segment) ([]segment.Segment, Stats, error) {
	var st Stats
	var out []segment.Segment
	for _, g := range groups(segs) {
		text := joinText(g)
		if longestBareRun(text) < bareRun {
			out = append(out, g...)
			continue
		}
		resp, err := client.Generate(ctx, llm.Request{Model: model, System: system, Prompt: text, Temperature: 0.1, MaxTokens: 4096})
		if err != nil {
			return nil, st, fmt.Errorf("punctuate: %w", err)
		}
		st.Usage.Add(resp.Usage)
		fixed := strings.Join(strings.Fields(resp.Text), " ")
		if wordMatch(text, fixed) < minMatch {
			out = append(out, g...) // the model rewrote the text: keep the original
			st.Rejected++
			continue
		}
		st.Restored++
		out = append(out, segment.Segment{Text: fixed, S: g[0].S, E: g[len(g)-1].E, AvgLogprob: g[0].AvgLogprob, NoSpeechProb: g[0].NoSpeechProb})
	}
	return out, st, nil
}

// groups splits segments into runs of about groupWords words, at segment borders.
func groups(segs []segment.Segment) [][]segment.Segment {
	var out [][]segment.Segment
	var cur []segment.Segment
	n := 0
	for _, s := range segs {
		cur = append(cur, s)
		n += len(strings.Fields(s.Text))
		if n >= groupWords {
			out = append(out, cur)
			cur, n = nil, 0
		}
	}
	if len(cur) > 0 {
		out = append(out, cur)
	}
	return out
}

func joinText(g []segment.Segment) string {
	parts := make([]string, 0, len(g))
	for _, s := range g {
		if t := strings.TrimSpace(s.Text); t != "" {
			parts = append(parts, t)
		}
	}
	return strings.Join(parts, " ")
}

// minMatch is how much of the word sequence must survive unchanged. The model may
// fix a misheard name ("olsen" -> "Olufsen") or drop a stray "uh"; the cutter aligns
// text to word timings, so small differences are safe, a rewrite is not.
const minMatch = 0.97

// wordMatch is 2*LCS/(len(a)+len(b)) over the normalised word sequences.
func wordMatch(a, b string) float64 {
	wa, wb := normWords(a), normWords(b)
	if len(wa)+len(wb) == 0 {
		return 1
	}
	prev := make([]int, len(wb)+1)
	cur := make([]int, len(wb)+1)
	for i := 1; i <= len(wa); i++ {
		for j := 1; j <= len(wb); j++ {
			switch {
			case wa[i-1] == wb[j-1]:
				cur[j] = prev[j-1] + 1
			case prev[j] >= cur[j-1]:
				cur[j] = prev[j]
			default:
				cur[j] = cur[j-1]
			}
		}
		prev, cur = cur, prev
	}
	return 2 * float64(prev[len(wb)]) / float64(len(wa)+len(wb))
}

func normWords(s string) []string {
	var out []string
	for _, w := range strings.Fields(s) {
		if n := segment.Norm(w); n != "" {
			out = append(out, n)
		}
	}
	return out
}
