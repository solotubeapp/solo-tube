// Package pron reads the pre-generated pronunciation data: per-lemma tips (with IPA
// corrections, and hand-written corrections of the meaning) written for one native
// language, and the manifest of Kokoro audio clips produced by tools/tts. stctl
// import-pronunciation joins them into dictionary rows.
package pron

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
	"net/url"
	"strings"
	"unicode/utf8"
)

// MaxTipRunes bounds a tip so it fits the word sheet's single hint line (two at most).
const MaxTipRunes = 160

// MaxMeaningRunes and MaxDefinitionRunes bound corrected meanings like the generator's
// ("max 70 characters") and keep a definition to a sentence or two.
const (
	MaxMeaningRunes    = 70
	MaxDefinitionRunes = 200
)

// Tip is one line of backend/data/pron_tips/<lang>.jsonl.
type Tip struct {
	Lemma string `json:"lemma"`
	Tip   string `json:"tip"`
	IPAUS string `json:"ipa_us,omitempty"` // corrected IPA; empty keeps the dictionary's
	IPAUK string `json:"ipa_uk,omitempty"`
	// Corrected part of speech, meaning and definition (of the lemma itself); empty keeps
	// the dictionary's. Used where the generated entry described an inflected form
	// ("countries", "said") instead of the lemma.
	POS        string `json:"pos,omitempty"`
	Meaning    string `json:"meaning,omitempty"`
	Definition string `json:"definition,omitempty"`
	Source     string `json:"source"`
	Version    int    `json:"version"`
}

// CorrectsMeaning reports whether t carries a hand-written meaning correction.
func (t Tip) CorrectsMeaning() bool { return t.POS != "" || t.Meaning != "" || t.Definition != "" }

// ReadTips parses a tips JSONL stream, rejecting duplicates, empty lemmas and tips that
// would overflow the sheet.
func ReadTips(r io.Reader) ([]Tip, error) {
	sc := bufio.NewScanner(r)
	sc.Buffer(make([]byte, 64*1024), 1024*1024)
	seen := map[string]bool{}
	var out []Tip
	for n := 1; sc.Scan(); n++ {
		line := strings.TrimSpace(sc.Text())
		if line == "" {
			continue
		}
		var t Tip
		if err := json.Unmarshal([]byte(line), &t); err != nil {
			return nil, fmt.Errorf("line %d: %w", n, err)
		}
		t.Lemma, t.Tip = strings.TrimSpace(t.Lemma), strings.TrimSpace(t.Tip)
		t.IPAUS, t.IPAUK = strings.TrimSpace(t.IPAUS), strings.TrimSpace(t.IPAUK)
		t.POS, t.Meaning, t.Definition = strings.TrimSpace(t.POS), strings.TrimSpace(t.Meaning), strings.TrimSpace(t.Definition)
		switch {
		case t.Lemma == "":
			return nil, fmt.Errorf("line %d: empty lemma", n)
		case seen[t.Lemma]:
			return nil, fmt.Errorf("line %d: duplicate lemma %q", n, t.Lemma)
		case utf8.RuneCountInString(t.Tip) > MaxTipRunes:
			return nil, fmt.Errorf("line %d: tip for %q is longer than %d characters", n, t.Lemma, MaxTipRunes)
		case !validIPA(t.IPAUS) || !validIPA(t.IPAUK):
			return nil, fmt.Errorf("line %d: IPA for %q must be written between slashes", n, t.Lemma)
		case utf8.RuneCountInString(t.Meaning) > MaxMeaningRunes:
			return nil, fmt.Errorf("line %d: meaning for %q is longer than %d characters", n, t.Lemma, MaxMeaningRunes)
		case utf8.RuneCountInString(t.Definition) > MaxDefinitionRunes:
			return nil, fmt.Errorf("line %d: definition for %q is longer than %d characters", n, t.Lemma, MaxDefinitionRunes)
		case (t.POS != "" || t.Definition != "") && t.Meaning == "":
			return nil, fmt.Errorf("line %d: a corrected part of speech or definition for %q needs its meaning too", n, t.Lemma)
		}
		seen[t.Lemma] = true
		out = append(out, t)
	}
	return out, sc.Err()
}

func validIPA(s string) bool {
	return s == "" || len(s) > 2 && strings.HasPrefix(s, "/") && strings.HasSuffix(s, "/")
}

// Clip is one rendered file of the manifest.
type Clip struct {
	Path     string  `json:"path"` // relative to the audio root, e.g. "v1/apple-3f2a1c/us.mp3"
	SHA256   string  `json:"sha256"`
	Bytes    int64   `json:"bytes"`
	Duration float64 `json:"duration"`
}

// Manifest is tools/tts/generate.py's manifest.json.
type Manifest struct {
	Version string `json:"version"`
	Entries map[string]struct {
		Slug  string          `json:"slug"`
		Files map[string]Clip `json:"files"` // us, uk, us-slow, uk-slow
	} `json:"entries"`
	Failures []json.RawMessage `json:"failures"`
}

// ReadManifest parses an audio manifest.
func ReadManifest(r io.Reader) (Manifest, error) {
	var m Manifest
	if err := json.NewDecoder(r).Decode(&m); err != nil {
		return m, err
	}
	for lemma, e := range m.Entries {
		for name, c := range e.Files {
			if c.Path == "" || strings.HasPrefix(c.Path, "/") || strings.Contains(c.Path, "..") {
				return m, fmt.Errorf("manifest: %s/%s has an invalid path %q", lemma, name, c.Path)
			}
		}
	}
	return m, nil
}

// Audio returns the absolute (or app-relative) URLs of a lemma's US and UK clips. A lemma
// is only given audio when all four clips (US, UK and both Slow versions) exist, so the
// Slow button never points at a missing file.
func (m Manifest) Audio(base, lemma string) (us, uk string, ok bool) {
	e, found := m.Entries[lemma]
	if !found {
		return "", "", false
	}
	for _, name := range []string{"us", "uk", "us-slow", "uk-slow"} {
		if _, has := e.Files[name]; !has {
			return "", "", false
		}
	}
	us, uk = JoinURL(base, e.Files["us"].Path), JoinURL(base, e.Files["uk"].Path)
	if SlowURL(us) != JoinURL(base, e.Files["us-slow"].Path) || SlowURL(uk) != JoinURL(base, e.Files["uk-slow"].Path) {
		return "", "", false // the Slow clips must follow the naming convention clients rely on
	}
	return us, uk, true
}

// JoinURL joins a base URL (absolute "https://cdn/audio" or app-relative "data/audio")
// and a manifest path, escaping each path segment.
func JoinURL(base, path string) string {
	segs := strings.Split(path, "/")
	for i, s := range segs {
		segs[i] = url.PathEscape(s)
	}
	base = strings.TrimRight(base, "/")
	if base == "" {
		return strings.Join(segs, "/")
	}
	return base + "/" + strings.Join(segs, "/")
}

// SlowURL derives the Slow (0.7x) clip of a normal-speed clip by convention:
// ".../us.mp3" -> ".../us-slow.mp3". Returns "" for an empty or non-mp3 URL.
func SlowURL(u string) string {
	q := ""
	if i := strings.IndexAny(u, "?#"); i >= 0 {
		u, q = u[:i], u[i:]
	}
	if !strings.HasSuffix(u, ".mp3") {
		return ""
	}
	return strings.TrimSuffix(u, ".mp3") + "-slow.mp3" + q
}
