package pron

import (
	"os"
	"path/filepath"
	"regexp"
	"testing"
)

// The checked-in tips files parse, and no hand-written meaning describes an inflected
// form instead of the lemma (the generator's old mistake: "các quốc gia" for country,
// "đang nói" for say).
func TestTipsData(t *testing.T) {
	files, err := filepath.Glob("../../data/pron_tips/*.jsonl")
	if err != nil || len(files) == 0 {
		t.Fatalf("no tips files: %v", err)
	}
	inflected := regexp.MustCompile(`(?i)(số nhiều của|dạng số nhiều|quá khứ của|dạng quá khứ|quá khứ phân từ|v-ing|tiếp diễn|so sánh hơn của|so sánh nhất của|dạng phủ định của|^(các|những|đang|đã|được|bị) )`)
	negative := regexp.MustCompile(`(?i)(n't| not)$`)
	for _, f := range files {
		r, err := os.Open(f)
		if err != nil {
			t.Fatal(err)
		}
		tips, err := ReadTips(r)
		r.Close()
		if err != nil {
			t.Fatalf("%s: %v", f, err)
		}
		for _, tip := range tips {
			if inflected.MatchString(tip.Meaning) || inflected.MatchString(tip.Definition) {
				// Negative contractions and phrases are entries of their own, and "could"
				// is a modal whose base form is also the past of "can".
				if negative.MatchString(tip.Lemma) || tip.Lemma == "could" {
					continue
				}
				t.Errorf("%s: %q: meaning %q / definition %q describes an inflected form", filepath.Base(f), tip.Lemma, tip.Meaning, tip.Definition)
			}
		}
	}
}
