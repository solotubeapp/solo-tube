package httpapi

import (
	"context"
	"slices"
	"strings"
	"testing"

	"github.com/solotubeapp/solo-tube/backend/internal/dict"
	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// Imported tips, IPA corrections and Kokoro clip URLs reach the dictionary API and the
// static export; Slow URLs are derived; empty fields keep the stored values.
func TestImportPronunciation(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	must(t, e.st.SaveDictEntry(ctx, store.DictEntry{Lemma: "think", Lang: "vi", IPAUS: "/ˈθɪŋkɪŋ/", IPAUK: "/ˈθɪŋkɪŋ/", POS: "verb",
		Meaning: "nghĩ", Tip: "old tip", Source: "llm:test", Quality: 1}, []string{"think", "thinking"}))
	must(t, e.st.SaveDictEntry(ctx, store.DictEntry{Lemma: "zebra", Lang: "vi", IPAUS: "/ˈziːbrə/", IPAUK: "/ˈzebrə/", POS: "noun",
		Meaning: "ngựa vằn", Tip: "keep me", Source: "llm:test", Quality: 1}, []string{"zebra"}))

	n, missing, err := e.st.ImportPronunciation(ctx, "vi", []store.PronUpdate{
		{Lemma: "think", Tip: `"th" là /θ/.`, IPAUS: "/θɪŋk/", IPAUK: "/θɪŋk/",
			AudioUS: "https://cdn.example.com/audio/v1/think/us.mp3", AudioUK: "https://cdn.example.com/audio/v1/think/uk.mp3"},
		{Lemma: "zebra", AudioUS: "https://cdn.example.com/audio/v1/zebra/us.mp3", AudioUK: "https://cdn.example.com/audio/v1/zebra/uk.mp3"},
		{Lemma: "nope", Tip: "x"},
	})
	must(t, err)
	if n != 2 || !slices.Equal(missing, []string{"nope"}) {
		t.Fatalf("updated %d, missing %v", n, missing)
	}

	var entry map[string]any
	if code := e.do("GET", "/v1/dictionary/thinking?lang=vi", "dev:alice", nil, &entry); code != 200 {
		t.Fatalf("lookup: %d", code)
	}
	want := map[string]string{
		"lemma": "think", "tip": `"th" là /θ/.`, "ipa_us": "/θɪŋk/", "meaning": "nghĩ",
		"audio_us":      "https://cdn.example.com/audio/v1/think/us.mp3",
		"audio_uk":      "https://cdn.example.com/audio/v1/think/uk.mp3",
		"audio_us_slow": "https://cdn.example.com/audio/v1/think/us-slow.mp3",
		"audio_uk_slow": "https://cdn.example.com/audio/v1/think/uk-slow.mp3",
	}
	for k, v := range want {
		if entry[k] != v {
			t.Errorf("%s = %v, want %q", k, entry[k], v)
		}
	}

	entries, forms, err := e.st.DictionaryDump(ctx, "vi")
	must(t, err)
	z := entries["zebra"]
	if z.Tip != "keep me" || z.IPAUK != "/ˈzebrə/" || z.AudioUKSlow != "https://cdn.example.com/audio/v1/zebra/uk-slow.mp3" {
		t.Fatalf("export zebra = %+v", z)
	}
	if forms["thinking"] != "think" {
		t.Fatalf("forms = %v", forms)
	}

	// An entry without audio has no Slow fields in its JSON (older clients see no change).
	must(t, e.st.SaveDictEntry(ctx, store.DictEntry{Lemma: "quiet", Lang: "vi", Meaning: "yên lặng", Source: "llm:test", Quality: 1}, []string{"quiet"}))
	entry = nil
	if code := e.do("GET", "/v1/dictionary/quiet?lang=vi", "dev:alice", nil, &entry); code != 200 {
		t.Fatalf("lookup quiet: %d", code)
	}
	if _, has := entry["audio_us_slow"]; has || entry["audio_us"] != "" {
		t.Fatalf("entry without audio: %v", entry)
	}
}

// Hand-written meaning corrections from the tips file replace a generated entry that
// described an inflected form, and make it curated: the generator never writes over it.
func TestImportMeaningCorrection(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	must(t, e.st.SaveDictEntry(ctx, store.DictEntry{Lemma: "country", Lang: "vi", POS: "noun", Meaning: "các quốc gia",
		Definition: "Dạng số nhiều của 'country'.", Tip: "COUN-try", Source: "llm:test", Quality: dict.QualityLLM}, []string{"country", "countries"}))

	_, missing, err := e.st.ImportPronunciation(ctx, "vi", []store.PronUpdate{
		{Lemma: "country", Meaning: "đất nước; quốc gia", Definition: "Một quốc gia có lãnh thổ riêng."},
	})
	must(t, err)
	if len(missing) != 0 {
		t.Fatalf("missing %v", missing)
	}
	got, err := e.st.GetDictEntry(ctx, "country", "vi")
	must(t, err)
	if got.Meaning != "đất nước; quốc gia" || got.Definition != "Một quốc gia có lãnh thổ riêng." || got.POS != "noun" || got.Tip != "COUN-try" {
		t.Fatalf("corrected entry = %+v", got)
	}
	if got.Quality != store.QualityCurated {
		t.Fatalf("quality = %d, want curated", got.Quality)
	}

	// A later generation (e.g. for a new form) leaves the corrected meaning alone.
	must(t, e.st.SaveDictEntry(ctx, store.DictEntry{Lemma: "country", Lang: "vi", POS: "noun", Meaning: "các quốc gia",
		Definition: "Số nhiều.", Source: "llm:test", Quality: dict.QualityLLM}, []string{"countries"}))
	got, err = e.st.GetDictEntry(ctx, "country", "vi")
	must(t, err)
	if got.Meaning != "đất nước; quốc gia" {
		t.Fatalf("generator overwrote a corrected meaning: %+v", got)
	}
}

// scriptedLLM answers dictionary generation with a fixed JSON array.
type scriptedLLM struct{ text string }

func (s scriptedLLM) Generate(context.Context, llm.Request) (llm.Response, error) {
	return llm.Response{Text: s.text, Model: "fake"}, nil
}
func (scriptedLLM) Embed(context.Context, string, []string, int) ([][]float32, error) {
	return nil, nil
}

// When the model answers for an inflected form and for its lemma, the lemma's own entry
// wins whatever the order, and a later answer for another form doesn't replace it.
func TestGenerateKeepsTheLemmaMeaning(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	item := func(form, meaning string) string {
		return `{"form":"` + form + `","is_word":true,"lemma":"say","pos":"verb","ipa_us":"/seɪ/","ipa_uk":"/seɪ/","meaning":"` + meaning + `","definition":"x","tip":"y"}`
	}
	d := &dict.Service{Store: e.st, Model: "fake", LLM: scriptedLLM{`[` + item("say", "nói") + `,` + item("saying", "đang nói") + `]`}}
	must(t, d.Generate(ctx, []string{"say", "saying"}, "vi"))
	d.LLM = scriptedLLM{`[` + item("said", "đã nói") + `]`}
	must(t, d.Generate(ctx, []string{"said"}, "vi"))
	got, err := e.st.GetDictEntry(ctx, "say", "vi")
	must(t, err)
	if got.Meaning != "nói" {
		t.Fatalf("say = %q, want the lemma's meaning", got.Meaning)
	}
	for _, f := range []string{"saying", "said"} {
		if l, err := e.st.LemmaOf(ctx, f); err != nil || l != "say" {
			t.Fatalf("%s -> %q (%v)", f, l, err)
		}
	}

	// Reversed order in one batch: the inflected answer comes first, the lemma's still wins.
	d.LLM = scriptedLLM{`[` + strings.ReplaceAll(item("tells", "đang kể"), `"say"`, `"tell"`) + `,` + strings.ReplaceAll(item("tell", "kể; bảo"), `"say"`, `"tell"`) + `]`}
	must(t, d.Generate(ctx, []string{"tells", "tell"}, "vi"))
	got, err = e.st.GetDictEntry(ctx, "tell", "vi")
	must(t, err)
	if got.Meaning != "kể; bảo" {
		t.Fatalf("tell = %q, want the lemma's meaning", got.Meaning)
	}
}
