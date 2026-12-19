package pipeline

import (
	"strings"
	"unicode"

	"github.com/solotubeapp/solo-tube/backend/internal/segment"
	"github.com/solotubeapp/solo-tube/backend/internal/translate"
)

// Issue is one QA finding stored in subtitle_tracks.qa_issues.
type Issue struct {
	Code   string  `json:"code"`
	Detail string  `json:"detail,omitempty"`
	Cues   []int   `json:"cues,omitempty"`
	Weight float64 `json:"weight"`
}

// QAReport is the automatic quality gate result (plan: "QA tự động trước khi xuất bản").
type QAReport struct {
	Score   float64 `json:"score"`
	Issues  []Issue `json:"issues"`
	Publish bool    `json:"publish"`
}

// PublishThreshold is the minimum score for a track to go live without manual review.
const PublishThreshold = 0.8

// QAOriginal checks the English track: cut rules and STT confidence.
func QAOriginal(cues []segment.Cue, segs []segment.Segment) QAReport {
	r := QAReport{Score: 1}
	if len(cues) == 0 {
		r.add(Issue{Code: "empty", Weight: 1})
		return r.finish()
	}
	st := segment.Measure(cues)
	frac := func(n int) float64 { return float64(n) / float64(len(cues)) }
	if st.OverChars > 0 {
		r.add(Issue{Code: "cue_too_long", Detail: itoa(st.OverChars), Weight: min(0.3, frac(st.OverChars)*3)})
	}
	if st.OverDur > 0 {
		r.add(Issue{Code: "cue_too_slow", Detail: itoa(st.OverDur), Weight: min(0.2, frac(st.OverDur)*2)})
	}
	if st.Overlaps > 0 {
		r.add(Issue{Code: "cue_overlap", Detail: itoa(st.Overlaps), Weight: min(0.3, frac(st.Overlaps)*5)})
	}
	if frac(st.OverCPS) > 0.15 {
		r.add(Issue{Code: "reading_speed", Detail: itoa(st.OverCPS), Weight: 0.1})
	}
	// STT confidence: low average log-probability or segments that are probably music/silence.
	if len(segs) > 0 {
		var lp float64
		lowConf, noSpeech, repeats := 0, 0, 0
		for i, s := range segs {
			lp += s.AvgLogprob
			if s.AvgLogprob < -1.0 {
				lowConf++
			}
			if s.NoSpeechProb > 0.8 && len(strings.Fields(s.Text)) < 4 {
				noSpeech++
			}
			if i > 0 && strings.EqualFold(strings.TrimSpace(s.Text), strings.TrimSpace(segs[i-1].Text)) && len(s.Text) > 10 {
				repeats++ // Whisper hallucination loop
			}
		}
		n := float64(len(segs))
		if mean := lp / n; mean < -0.6 {
			r.add(Issue{Code: "stt_low_confidence", Detail: ftoa(mean), Weight: 0.3})
		}
		if float64(lowConf)/n > 0.1 {
			r.add(Issue{Code: "stt_low_confidence_segments", Detail: itoa(lowConf), Weight: 0.15})
		}
		if float64(noSpeech)/n > 0.1 {
			r.add(Issue{Code: "stt_no_speech", Detail: itoa(noSpeech), Weight: 0.15})
		}
		if repeats >= 3 {
			r.add(Issue{Code: "stt_repetition", Detail: itoa(repeats), Weight: 0.3})
		}
	}
	return r.finish()
}

// QATranslation checks a translated track against its English cues.
func QATranslation(cues []segment.Cue, res translate.Result) QAReport {
	r := QAReport{Score: 1}
	if len(res.Missing) > 0 {
		r.add(Issue{Code: "missing_lines", Cues: res.Missing, Weight: min(1, float64(len(res.Missing))/float64(max(1, len(cues)))*10+0.25)})
	}
	byID := make(map[int]string, len(res.Lines))
	for _, l := range res.Lines {
		byID[l.ID] = l.Text
	}
	var untranslated, tooLong []int
	for _, c := range cues {
		tr := byID[c.ID]
		if tr == "" {
			continue
		}
		if looksUntranslated(c.Text, tr) {
			untranslated = append(untranslated, c.ID)
		}
		if len([]rune(tr)) > 2*len([]rune(c.Text))+20 {
			tooLong = append(tooLong, c.ID)
		}
	}
	n := float64(max(1, len(cues)))
	if len(untranslated) > 0 {
		r.add(Issue{Code: "untranslated", Cues: untranslated, Weight: min(0.5, float64(len(untranslated))/n*5)})
	}
	if len(tooLong) > 0 {
		r.add(Issue{Code: "translation_too_long", Cues: tooLong, Weight: min(0.2, float64(len(tooLong))/n*2)})
	}
	if len(res.Fixes) > 0 && float64(len(res.Fixes))/n > 0.25 {
		// The editor had to fix a quarter of the lines: the first pass was poor, worth a human look.
		r.add(Issue{Code: "many_editor_fixes", Detail: itoa(len(res.Fixes)), Weight: 0.25})
	}
	return r.finish()
}

func (r *QAReport) add(i Issue) {
	r.Issues = append(r.Issues, i)
	r.Score -= i.Weight
}

func (r QAReport) finish() QAReport {
	if r.Score < 0 {
		r.Score = 0
	}
	if r.Issues == nil {
		r.Issues = []Issue{}
	}
	r.Publish = r.Score >= PublishThreshold
	return r
}

// looksUntranslated is true when the translation is (almost) the English line again.
func looksUntranslated(en, tr string) bool {
	a, b := wordsOf(en), wordsOf(tr)
	if len(a) < 3 || len(b) == 0 {
		return false
	}
	set := map[string]bool{}
	for _, w := range a {
		set[w] = true
	}
	same := 0
	for _, w := range b {
		if set[w] {
			same++
		}
	}
	return float64(same)/float64(len(b)) > 0.7
}

func wordsOf(s string) []string {
	return strings.FieldsFunc(strings.ToLower(s), func(r rune) bool { return !unicode.IsLetter(r) && r != '\'' })
}
