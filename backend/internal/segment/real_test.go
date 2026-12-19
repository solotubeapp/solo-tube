package segment_test

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"

	"github.com/solotubeapp/solo-tube/backend/internal/segment"
	"github.com/solotubeapp/solo-tube/backend/internal/stt"
)

// TestRealTranscripts runs the cutter on real Whisper outputs when SOLOTUBE_STT_DIR
// points at a folder of Groq verbose_json files (kept out of the repo: they are
// transcripts of third-party videos).
func TestRealTranscripts(t *testing.T) {
	dir := os.Getenv("SOLOTUBE_STT_DIR")
	if dir == "" {
		t.Skip("SOLOTUBE_STT_DIR not set")
	}
	files, _ := filepath.Glob(filepath.Join(dir, "*.json"))
	if len(files) == 0 {
		t.Fatalf("no *.json in %s", dir)
	}
	for _, f := range files {
		t.Run(filepath.Base(f), func(t *testing.T) {
			raw, err := os.ReadFile(f)
			if err != nil {
				t.Fatal(err)
			}
			var v stt.GroqVerbose
			if err := json.Unmarshal(raw, &v); err != nil {
				t.Fatal(err)
			}
			tr := stt.FromGroq(v, 0)
			cues := segment.Cut(tr.Segments, tr.Words)
			st := segment.Measure(cues)
			t.Logf("cues=%d maxChars=%d overChars=%d overDur=%d underDur=%d overCPS=%d wpm=%.0f",
				st.Cues, st.MaxChars, st.OverChars, st.OverDur, st.UnderDur, st.OverCPS, st.WordsPerMinute)
			short, total := 0, 0
			for _, c := range cues {
				n := len([]rune(c.Text))
				total += n
				if n < 20 {
					short++
				}
			}
			t.Logf("avgChars=%.1f short(<20)=%d", float64(total)/float64(len(cues)), short)
			if st.Overlaps > 0 || st.OverChars > 0 {
				t.Errorf("hard limits broken: %+v", st)
			}
			if float64(st.UnderDur) > 0.03*float64(st.Cues) {
				t.Errorf("too many cues under %.1fs: %d of %d", segment.MinDuration, st.UnderDur, st.Cues)
			}
		})
	}
}
