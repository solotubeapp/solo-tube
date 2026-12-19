package pron

import (
	"strings"
	"testing"
)

func TestReadTips(t *testing.T) {
	in := `{"lemma":"think","tip":"\"th\" là /θ/.","source":"claude","version":1}

{"lemma":" old ","tip":" Cuối /ld/. ","ipa_us":"/oʊld/","ipa_uk":"/əʊld/","source":"claude","version":1}
`
	tips, err := ReadTips(strings.NewReader(in))
	if err != nil {
		t.Fatal(err)
	}
	if len(tips) != 2 || tips[1].Lemma != "old" || tips[1].Tip != "Cuối /ld/." || tips[1].IPAUK != "/əʊld/" {
		t.Fatalf("tips = %+v", tips)
	}
	if tips[0].CorrectsMeaning() {
		t.Fatal("a tip without corrections corrects the meaning")
	}

	fixed, err := ReadTips(strings.NewReader(`{"lemma":"country","tip":"x","pos":" noun ","meaning":" đất nước; quốc gia ","definition":"Một quốc gia.","source":"claude","version":1}`))
	if err != nil {
		t.Fatal(err)
	}
	if f := fixed[0]; !f.CorrectsMeaning() || f.POS != "noun" || f.Meaning != "đất nước; quốc gia" || f.Definition != "Một quốc gia." {
		t.Fatalf("correction = %+v", f)
	}
	for name, bad := range map[string]string{
		"duplicate": `{"lemma":"a","tip":"x"}` + "\n" + `{"lemma":"a","tip":"y"}`,
		"empty":     `{"lemma":" ","tip":"x"}`,
		"too long":  `{"lemma":"a","tip":"` + strings.Repeat("ư", MaxTipRunes+1) + `"}`,
		"ipa":       `{"lemma":"a","tip":"x","ipa_us":"eɪ"}`,
		"json":      `{"lemma":`,
		"meaning":   `{"lemma":"a","tip":"x","meaning":"` + strings.Repeat("ư", MaxMeaningRunes+1) + `"}`,
		"def":       `{"lemma":"a","tip":"x","meaning":"một","definition":"` + strings.Repeat("ư", MaxDefinitionRunes+1) + `"}`,
		"def alone": `{"lemma":"a","tip":"x","definition":"Mạo từ."}`,
		"pos alone": `{"lemma":"a","tip":"x","pos":"determiner"}`,
	} {
		if _, err := ReadTips(strings.NewReader(bad)); err == nil {
			t.Errorf("%s: accepted", name)
		}
	}
}

const manifest = `{"version":"v1","entries":{
 "Apple":{"slug":"apple-3c1d2e","files":{
   "us":{"path":"v1/apple-3c1d2e/us.mp3"},"uk":{"path":"v1/apple-3c1d2e/uk.mp3"},
   "us-slow":{"path":"v1/apple-3c1d2e/us-slow.mp3"},"uk-slow":{"path":"v1/apple-3c1d2e/uk-slow.mp3"}}},
 "i am":{"slug":"i-am","files":{
   "us":{"path":"v1/i-am/us.mp3"},"uk":{"path":"v1/i-am/uk.mp3"},
   "us-slow":{"path":"v1/i-am/us-slow.mp3"},"uk-slow":{"path":"v1/i-am/uk-slow.mp3"}}},
 "half":{"slug":"half","files":{"us":{"path":"v1/half/us.mp3"},"uk":{"path":"v1/half/uk.mp3"}}}
},"failures":[{"lemma":"half","accent":"us","tag":"-slow","error":"boom"}]}`

func TestManifestAudio(t *testing.T) {
	m, err := ReadManifest(strings.NewReader(manifest))
	if err != nil {
		t.Fatal(err)
	}
	us, uk, ok := m.Audio("https://cdn.example.com/audio/", "Apple")
	if !ok || us != "https://cdn.example.com/audio/v1/apple-3c1d2e/us.mp3" || uk != "https://cdn.example.com/audio/v1/apple-3c1d2e/uk.mp3" {
		t.Fatalf("Apple: %q %q %v", us, uk, ok)
	}
	if us, _, ok := m.Audio("data/audio", "i am"); !ok || us != "data/audio/v1/i-am/us.mp3" {
		t.Fatalf("relative base: %q %v", us, ok)
	}
	if _, _, ok := m.Audio("data/audio", "half"); ok {
		t.Fatal("lemma without its Slow clips got audio")
	}
	if _, _, ok := m.Audio("data/audio", "missing"); ok {
		t.Fatal("unknown lemma got audio")
	}
	if len(m.Failures) != 1 {
		t.Fatalf("failures = %d", len(m.Failures))
	}
	for _, p := range []string{"/etc/passwd", "../x.mp3", ""} {
		bad := `{"entries":{"a":{"files":{"us":{"path":"` + p + `"}}}}}`
		if _, err := ReadManifest(strings.NewReader(bad)); err == nil {
			t.Errorf("path %q accepted", p)
		}
	}
}

func TestURLs(t *testing.T) {
	cases := []struct{ base, path, want string }{
		{"https://cdn.example.com/audio", "v1/a b/us.mp3", "https://cdn.example.com/audio/v1/a%20b/us.mp3"},
		{"data/audio/", "v1/x/uk.mp3", "data/audio/v1/x/uk.mp3"},
		{"", "v1/x/uk.mp3", "v1/x/uk.mp3"},
	}
	for _, c := range cases {
		if got := JoinURL(c.base, c.path); got != c.want {
			t.Errorf("JoinURL(%q, %q) = %q, want %q", c.base, c.path, got, c.want)
		}
	}
	slow := map[string]string{
		"data/audio/v1/x/us.mp3":           "data/audio/v1/x/us-slow.mp3",
		"https://c/a/v1/x/uk.mp3?v=3#frag": "https://c/a/v1/x/uk-slow.mp3?v=3#frag",
		"":                                 "",
		"https://c/a/x.ogg":                "",
	}
	for in, want := range slow {
		if got := SlowURL(in); got != want {
			t.Errorf("SlowURL(%q) = %q, want %q", in, got, want)
		}
	}
}

// A Slow clip stored under another name than the convention clients derive from the
// normal clip's URL gives the lemma no audio at all.
func TestAudioSlowNamingConvention(t *testing.T) {
	m, err := ReadManifest(strings.NewReader(`{"entries": {"apple": {"files": {
		"us": {"path": "v1/apple/us.mp3"}, "uk": {"path": "v1/apple/uk.mp3"},
		"us-slow": {"path": "v1/apple/us_slow.mp3"}, "uk-slow": {"path": "v1/apple/uk-slow.mp3"}}}}}`))
	if err != nil {
		t.Fatal(err)
	}
	if us, uk, ok := m.Audio("https://cdn/audio", "apple"); ok || us != "" || uk != "" {
		t.Fatalf("misnamed slow clip accepted: %q %q", us, uk)
	}
}

func TestReadManifestBadJSON(t *testing.T) {
	if _, err := ReadManifest(strings.NewReader(`{"entries": [`)); err == nil {
		t.Fatal("broken manifest accepted")
	}
}
