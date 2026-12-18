package pipeline

import (
	"fmt"
	"testing"

	"github.com/solotubeapp/solo-tube/backend/internal/segment"
	"github.com/solotubeapp/solo-tube/backend/internal/translate"
)

func goodCues(n int) ([]segment.Cue, []segment.Segment) {
	var cues []segment.Cue
	var segs []segment.Segment
	for i := 0; i < n; i++ {
		s := float64(i) * 3
		txt := fmt.Sprintf("This is a perfectly normal sentence %d.", i)
		cues = append(cues, segment.Cue{ID: i + 1, Start: s, End: s + 2.8, Text: txt})
		segs = append(segs, segment.Segment{Text: txt, S: s, E: s + 2.8, AvgLogprob: -0.2, NoSpeechProb: 0.01})
	}
	return cues, segs
}

func TestQAOriginalPassesCleanTrack(t *testing.T) {
	cues, segs := goodCues(40)
	r := QAOriginal(cues, segs)
	if !r.Publish || r.Score != 1 || len(r.Issues) != 0 {
		t.Fatalf("clean track flagged: %+v", r)
	}
}

func TestQAOriginalCatchesHallucinationLoop(t *testing.T) {
	cues, segs := goodCues(40)
	for i := 10; i < 16; i++ {
		segs[i].Text = "Thank you for watching this video."
	}
	segs[20].AvgLogprob, segs[21].AvgLogprob = -3, -3
	for i := range segs {
		segs[i].AvgLogprob -= 0.6
	}
	r := QAOriginal(cues, segs)
	if r.Publish {
		t.Fatalf("hallucinating low-confidence track published: %+v", r)
	}
}

func TestQAOriginalEmpty(t *testing.T) {
	if r := QAOriginal(nil, nil); r.Publish {
		t.Fatal("empty track published")
	}
}

func TestQATranslation(t *testing.T) {
	cues, _ := goodCues(20)
	lines := make([]translate.Line, len(cues))
	for i, c := range cues {
		lines[i] = translate.Line{ID: c.ID, Text: fmt.Sprintf("Đây là một câu hoàn toàn bình thường %d.", i)}
	}
	if r := QATranslation(cues, translate.Result{Lines: lines}); !r.Publish {
		t.Fatalf("good translation held: %+v", r)
	}
	// Five lines left in English and two missing: must be held for review.
	bad := append([]translate.Line(nil), lines...)
	for i := 0; i < 5; i++ {
		bad[i].Text = cues[i].Text
	}
	bad[10].Text, bad[11].Text = "", ""
	r := QATranslation(cues, translate.Result{Lines: bad, Missing: []int{11, 12}})
	if r.Publish {
		t.Fatalf("bad translation published: %+v", r)
	}
}
