package segment

import (
	"strings"
	"testing"
)

// fakeTimed times each word by its length at cps characters per second, with a short
// pause after a comma, as Whisper word timings roughly look.
func fakeTimed(s string, cps float64) ([]Segment, []Word) {
	var ws []Word
	t := 0.0
	for _, w := range strings.Fields(s) {
		d := float64(len(w)+1) / cps
		ws = append(ws, Word{W: strings.Trim(w, ",."), S: t, E: t + d})
		t += d + 0.03
		if strings.HasSuffix(w, ",") {
			t += 0.2
		}
	}
	return []Segment{{Text: s, S: 0, E: t}}, ws
}

// Lines from the first real batch run (2026-12-19) that were cut mid-phrase into
// fragments of about a second ("channel is underpinned").
func TestNoFragmentedPhrases(t *testing.T) {
	cases := []struct {
		text string
		bad  []string // "a|b": a cue must not end with a while the next starts with b
	}{
		{"Almost every single primitive building channel is underpinned by countless different lies, and we've got tons of evidence to prove it.",
			[]string{"building|channel", "underpinned|by"}},
		{"After sifting through forum post upon forum post about the ways in which these primitive builders lie, in order to generate sometimes up to 500 million views per video, users continued to mention one name over and over, crediting him as legitimate amongst the sea of phonies.",
			[]string{"forum|post", "over|and"}},
		// Adverbs and comparisons that close a phrase stay with it (review of e8a79f0).
		{"He looked at the empty house for a long moment, then turned around and walked back to the car without saying a word.",
			[]string{"turned|around"}},
		{"The deal that everyone had finally agreed upon was signed late on Friday night in a hotel in Geneva.",
			[]string{"agreed|upon", "upon|was"}},
		{"The change has to come from within the organisation itself rather than being imposed by some outside consultant.",
			[]string{"within|the", "rather|than"}},
		{"I asked him again and again whether he was sure, and every single time he told me the very same thing.",
			[]string{"he|was"}},
	}
	for _, cps := range []float64{14, 18} {
		for _, tc := range cases {
			segs, ws := fakeTimed(tc.text, cps)
			cues := Cut(segs, ws)
			for i := 1; i < len(cues); i++ {
				prev := strings.Fields(cues[i-1].Text)
				next := strings.Fields(cues[i].Text)
				pair := Norm(prev[len(prev)-1]) + "|" + Norm(next[0])
				for _, b := range tc.bad {
					if pair == b {
						t.Errorf("cps %.0f: cut %q | %q", cps, cues[i-1].Text, cues[i].Text)
					}
				}
			}
			for _, c := range cues {
				if n := len([]rune(c.Text)); n > oneLineChars+4 {
					t.Errorf("cps %.0f: cue too long for one line (%d): %q", cps, n, c.Text)
				}
			}
		}
	}
}

func TestLongCutKeepsTwoLinesAndFewerCues(t *testing.T) {
	text := "Anthropic, the AI company whose CEO has just asked his industry to slow the pace of AI development and ask the government to regulate everyone to make sure that they do, is expected to go public in the next few months, hoping to raise more money more quickly than any other company in history."
	for _, cps := range []float64{14, 18} {
		segs, ws := fakeTimed(text, cps)
		short, long := CutStyle(segs, ws, Short), CutStyle(segs, ws, Long)
		if len(long) >= len(short) {
			t.Errorf("cps %.0f: long cut has %d cues, short %d", cps, len(long), len(short))
		}
		var joined []string
		for _, c := range long {
			if n := len([]rune(c.Text)); n > MaxChars || n < 20 {
				t.Errorf("cps %.0f: long cue of %d chars: %q", cps, n, c.Text)
			}
			if c.End-c.Start > MaxDuration+0.05 {
				t.Errorf("cps %.0f: long cue of %.1f s", cps, c.End-c.Start)
			}
			joined = append(joined, c.Text)
		}
		if strings.Join(joined, " ") != text {
			t.Errorf("long cut lost words: %q", strings.Join(joined, " "))
		}
	}
	if Cut(nil, nil) != nil || CutStyle(nil, nil, Long) != nil {
		t.Error("empty input")
	}
}
