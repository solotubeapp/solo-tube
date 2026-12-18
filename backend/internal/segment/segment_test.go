package segment

import (
	"fmt"
	"strings"
	"testing"
)

// synth builds a transcript where every word lasts 0.3 s with 0.05 s gaps.
func synth(sentences ...string) ([]Segment, []Word) {
	var segs []Segment
	var words []Word
	t := 0.0
	for _, s := range sentences {
		start := t
		for _, w := range strings.Fields(s) {
			words = append(words, Word{W: strings.Trim(w, ".,?!"), S: t, E: t + 0.3})
			t += 0.35
		}
		segs = append(segs, Segment{Text: s, S: start, E: t})
		t += 0.4
	}
	return segs, words
}

func TestCutKeepsEveryWordInOrder(t *testing.T) {
	in := []string{
		"Hello everyone, and welcome back to the channel.",
		"Today we are going to talk about why Singapore became one of the richest countries in the world, and what other countries can learn from it.",
		"Let's get started.",
	}
	segs, words := synth(in...)
	cues := Cut(segs, words)
	if len(cues) < 3 {
		t.Fatalf("expected at least 3 cues, got %d", len(cues))
	}
	var got []string
	for _, c := range cues {
		got = append(got, c.Text)
	}
	if strings.Join(got, " ") != strings.Join(in, " ") {
		t.Fatalf("text changed:\n got %q\nwant %q", strings.Join(got, " "), strings.Join(in, " "))
	}
}

func TestCutRespectsLimits(t *testing.T) {
	long := strings.Repeat("this sentence just keeps going on and on without any punctuation at all ", 6)
	segs, words := synth(strings.TrimSpace(long)+".", "Short one.", "Another short one here.")
	cues := Cut(segs, words)
	for i, c := range cues {
		if c.ID != i+1 {
			t.Errorf("cue %d has id %d", i, c.ID)
		}
		if n := len([]rune(c.Text)); n > MaxChars {
			t.Errorf("cue %d has %d chars (max %d): %q", c.ID, n, MaxChars, c.Text)
		}
		if d := c.End - c.Start; d > MaxDuration+0.3 {
			t.Errorf("cue %d lasts %.2fs", c.ID, d)
		}
		if c.End <= c.Start {
			t.Errorf("cue %d has non-positive duration", c.ID)
		}
		if i > 0 && c.Start < cues[i-1].End-0.001 {
			t.Errorf("cue %d overlaps the previous one", c.ID)
		}
	}
	st := Measure(cues)
	if st.Overlaps != 0 || st.OverChars != 0 {
		t.Errorf("stats report problems: %+v", st)
	}
}

func TestCutDoesNotSplitAtTinyFragments(t *testing.T) {
	segs, words := synth("Yes.", "No.", "Well, maybe, I think we should talk about it later tonight.")
	cues := Cut(segs, words)
	for _, c := range cues {
		if c.End-c.Start < MinDuration-0.05 {
			t.Errorf("cue %q is shorter than the minimum: %.2fs", c.Text, c.End-c.Start)
		}
	}
}

func TestCutEmpty(t *testing.T) {
	if got := Cut(nil, nil); got != nil {
		t.Fatalf("expected nil, got %v", got)
	}
}

func TestAlignHandlesDifferences(t *testing.T) {
	a := []string{"the", "cat", "sat", "on", "the", "mat"}
	b := []string{"the", "cat", "um", "sat", "on", "mat"}
	pairs := align(a, b)
	if len(pairs) < 4 {
		t.Fatalf("expected at least 4 aligned tokens, got %v", pairs)
	}
	for _, p := range pairs {
		if a[p[0]] != b[p[1]] {
			t.Errorf("misaligned pair %v: %q vs %q", p, a[p[0]], b[p[1]])
		}
	}
}

func TestMeasureWordsPerMinute(t *testing.T) {
	cues := []Cue{{ID: 1, Start: 0, End: 30, Text: strings.TrimSpace(strings.Repeat("word ", 60))}}
	if wpm := Measure(cues).WordsPerMinute; wpm != 120 {
		t.Fatalf("wpm = %v, want 120", wpm)
	}
}

func BenchmarkCut(b *testing.B) {
	var in []string
	for i := 0; i < 400; i++ {
		in = append(in, fmt.Sprintf("Sentence number %d talks about a topic, and then it continues for a while longer.", i))
	}
	segs, words := synth(in...)
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		Cut(segs, words)
	}
}

// One line per cue when a natural break exists (Quoc, 2026-12-18: split after "rivers,").
func TestCutSplitsLongCueAtComma(t *testing.T) {
	segs, words := synth("Mesopotamia means between two rivers, the Tigris and the Euphrates.")
	cues := Cut(segs, words)
	if len(cues) != 2 || cues[0].Text != "Mesopotamia means between two rivers," || cues[1].Text != "the Tigris and the Euphrates." {
		t.Fatalf("got %+v", cues)
	}
}

// A comma inside a list of adjectives is not a break.
func TestCutNoSplitInsideAdjectiveList(t *testing.T) {
	segs, words := synth("Sumer was a hot, dry land.")
	if cues := Cut(segs, words); len(cues) != 1 {
		t.Fatalf("got %+v", cues)
	}
}

// Fast speech: a 69-character cue said in under 3 s still splits at the comma, as
// long as each part lasts at least minPartDuration (one line for ~1 s reads better
// than two lines for 2 s).
func TestCutSplitsFastSpeechAtComma(t *testing.T) {
	var words []Word
	text := "Those things do help, but what I've realized over the last few months."
	tm := 0.0
	for _, w := range strings.Fields(text) {
		words = append(words, Word{W: strings.Trim(w, ".,"), S: tm, E: tm + 0.19})
		tm += 0.22
	}
	cues := Cut([]Segment{{Text: text, S: 0, E: tm}}, words)
	if len(cues) < 2 || cues[0].Text != "Those things do help," {
		t.Fatalf("got %+v", cues)
	}
	for _, c := range cues {
		if len(c.Text) > oneLineChars {
			t.Errorf("cue longer than one line: %q", c.Text)
		}
	}
}

// A break never comes right before "of" when a better one exists ("part | of").
func TestCutAvoidsBreakBeforeOf(t *testing.T) {
	segs, words := synth("Sumer occupied the southern part of modern Iraq in the region called Mesopotamia.")
	for _, c := range Cut(segs, words) {
		if strings.HasPrefix(c.Text, "of ") {
			t.Fatalf("cue starts with of: %q", c.Text)
		}
	}
}
