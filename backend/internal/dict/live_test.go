package dict

import (
	"context"
	"os"
	"strings"
	"testing"

	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/translate"
)

// TestLiveGenerate calls the real model (needs GEMINI_API_KEY and SOLOTUBE_LIVE=1).
func TestLiveGenerate(t *testing.T) {
	if os.Getenv("SOLOTUBE_LIVE") == "" || os.Getenv("GEMINI_API_KEY") == "" {
		t.Skip("live test")
	}
	s := &Service{LLM: llm.NewGemini(os.Getenv("GEMINI_API_KEY")), Model: "gemini-3.1-flash-lite"}
	words := []string{"rediscovered", "Wednesday", "entrepreneur", "comfortable", "Singapore's", "squirrels", "thought", "isn't", "bayesian", "colonel", "zzzqx", "rose"}
	items, model, err := s.generateBatch(context.Background(), replaceLang(genSystem, "vi"), words)
	if err != nil {
		t.Fatal(err)
	}
	t.Logf("model %s", model)
	for _, it := range items {
		t.Logf("%v %-14s %-12s %-10s %-18s %-18s %s | %s", it.IsWord, it.Form, it.Lemma, it.POS, it.IPAUS, it.IPAUK, it.Meaning, it.Tip)
	}
	if len(items) != len(words) {
		t.Errorf("got %d items for %d words", len(items), len(words))
	}
}

func replaceLang(s, lang string) string {
	return strings.ReplaceAll(s, "{{LANG}}", translate.LangName(lang))
}
