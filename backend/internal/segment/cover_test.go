package segment

import (
	"strings"
	"testing"
)

// Words the recogniser did not time get the time between their timed neighbours.
func TestTokensInterpolateUntimedWords(t *testing.T) {
	segs := []Segment{{Text: "alpha mystery beta", S: 0, E: 3}}
	words := []Word{{W: "alpha", S: 0, E: 1}, {W: "beta", S: 2, E: 3}}
	toks := tokens(segs, words)
	if !toks[0].timed || toks[1].timed || toks[1].start != 1 || toks[1].end != 2 {
		t.Fatalf("%+v", toks)
	}
	// With no timed neighbour, the segment bounds are used.
	toks = tokens([]Segment{{Text: "lonely", S: 4, E: 5}}, nil)
	if toks[0].start != 4 || toks[0].end != 5 {
		t.Fatalf("%+v", toks)
	}
}

func TestAlignRecursesLeft(t *testing.T) {
	// The longest run is in the middle; "a" occurs only after it in b.
	got := align([]string{"a", "x", "y"}, []string{"z", "x", "y", "a"})
	if len(got) != 2 || got[0] != [2]int{1, 1} || got[1] != [2]int{2, 2} {
		t.Fatalf("%v", got)
	}
	got = align([]string{"p", "q", "x", "y"}, []string{"q", "r", "x", "y"})
	if len(got) != 3 || got[0] != [2]int{1, 0} {
		t.Fatalf("%v", got)
	}
}

func TestSentencesAbbreviations(t *testing.T) {
	tok := func(ws ...string) []token {
		var out []token
		for _, w := range ws {
			out = append(out, token{t: w})
		}
		return out
	}
	// "U.S." before a capitalised word ends the sentence, before "I" or lower case not.
	if s := sentences(tok("in", "the", "U.S.", "Then", "we", "left")); len(s) != 2 {
		t.Fatalf("%d sentences", len(s))
	}
	if s := sentences(tok("the", "U.S.", "economy", "grew.")); len(s) != 1 {
		t.Fatalf("%d sentences", len(s))
	}
}

// A cue squeezed under a second by the next one borrows time from a long previous cue.
func TestCutShortCueBorrowsTime(t *testing.T) {
	long := strings.Repeat("x", 90) + "."
	segs := []Segment{
		{Text: "Hello there my good friend.", S: 0, E: 3},
		{Text: "Yes.", S: 3, E: 3.2},
		{Text: long, S: 3.5, E: 6},
	}
	words := []Word{{W: "Hello", S: 0, E: 0.5}, {W: "there", S: 0.6, E: 1}, {W: "my", S: 1.1, E: 1.5}, {W: "good", S: 1.6, E: 2.2},
		{W: "friend", S: 2.3, E: 3}, {W: "Yes", S: 3, E: 3.2}, {W: long[:90], S: 3.5, E: 6}}
	cues := Cut(segs, words)
	if len(cues) != 3 || cues[1].Text != "Yes." {
		t.Fatalf("%+v", cues)
	}
	if cues[0].End != 2.5 || cues[1].Start != 2.5 || cues[1].End != 3.5 {
		t.Fatalf("%+v", cues)
	}
}

func TestMeasureFlags(t *testing.T) {
	st := Measure([]Cue{
		{Start: 0, End: 0.5, Text: "Too short"},
		{Start: 0.4, End: 1.4, Text: strings.Repeat("fast ", 6)},
	})
	if st.UnderDur != 1 || st.OverCPS != 1 || st.Overlaps != 1 {
		t.Fatalf("%+v", st)
	}
}
