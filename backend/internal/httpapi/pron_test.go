package httpapi

import (
	"context"
	"slices"
	"testing"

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
