// Package vocab ranks the words a channel's videos use often ("Words you'll hear
// often here" on a channel page). The app's static preview mirrors this ranking in
// app/lib/data/channel_vocab.dart; keep the two in step.
package vocab

import (
	"bufio"
	_ "embed"
	"math"
	"slices"
	"sort"
	"strings"
	"unicode/utf8"
)

//go:embed basic_en.txt
var basicEN string

// Tier of a word in basic_en.txt.
const (
	TierBasic  = 1 // every learner knows it: never shown
	TierCommon = 2 // everyday word: shown below CommonFromLevel only
	TierOther  = 3 // everything else
)

// CommonFromLevel is the learner level (1..10 scale, 5 = B1) from which TierCommon
// words are left out: by B1 a learner knows them.
const CommonFromLevel = 5

var tiers = parseTiers(basicEN)

func parseTiers(src string) map[string]int {
	out := map[string]int{}
	tier := 0
	sc := bufio.NewScanner(strings.NewReader(src))
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		switch {
		case line == "" || strings.HasPrefix(line, "#"):
		case line == "[tier1]":
			tier = TierBasic
		case line == "[tier2]":
			tier = TierCommon
		case tier != 0:
			if _, seen := out[line]; !seen {
				out[line] = tier
			}
		}
	}
	return out
}

// TierOf returns the tier of a lower-case lemma.
func TierOf(lemma string) int {
	if t, ok := tiers[lemma]; ok {
		return t
	}
	return TierOther
}

// BasicWords lists the TierBasic words (the store leaves them out in SQL).
func BasicWords() []string {
	out := make([]string, 0, 400)
	for w, t := range tiers {
		if t == TierBasic {
			out = append(out, w)
		}
	}
	sort.Strings(out)
	return out
}

// Stat is how a lemma occurs in a channel's sampled videos and in the catalog.
type Stat struct {
	Lemma  string
	Videos int // sampled videos of the channel that contain it
	Hits   int // occurrences in those videos
	DF     int // catalog videos that contain it (0 when not counted yet)
}

// Word is a ranked candidate.
type Word struct {
	Lemma string  `json:"lemma"`
	Score float64 `json:"score"`
	Tier  int     `json:"tier"`
}

// MaxCandidates is how many ranked words a channel keeps (the level filter and the
// dictionary pick the few shown from them).
const MaxCandidates = 60

// Rank scores a channel's words: frequent in the channel (occurrences, damped), spread
// over its videos (a word one video repeats is that video's topic, not the
// channel's), and rare in the catalog as a whole (inverse document frequency, so
// words every video uses sink). Basic words, names (capitalised lemmas) and words
// that are not plain lower-case letters are left out. sampled is the number of
// channel videos counted, catalog the number of ready videos.
func Rank(stats []Stat, sampled, catalog int) []Word {
	minVideos := 1
	if sampled >= 3 {
		minVideos = 2
	}
	out := make([]Word, 0, min(len(stats), MaxCandidates))
	for _, s := range stats {
		if !plainWord(s.Lemma) || s.Videos < minVideos || s.Hits <= 0 {
			continue
		}
		tier := TierOf(s.Lemma)
		if tier == TierBasic {
			continue
		}
		spread := float64(s.Videos) / float64(max(sampled, 1))
		df := min(max(s.DF, s.Videos), max(catalog, s.Videos))
		idf := math.Log(float64(max(catalog, 1)+1)/float64(df+1)) + 1
		score := math.Log1p(float64(s.Hits)) * math.Sqrt(spread) * idf
		out = append(out, Word{Lemma: s.Lemma, Score: math.Round(score*1000) / 1000, Tier: tier})
	}
	sort.SliceStable(out, func(i, j int) bool {
		if out[i].Score != out[j].Score {
			return out[i].Score > out[j].Score
		}
		return out[i].Lemma < out[j].Lemma
	})
	if len(out) > MaxCandidates {
		out = out[:MaxCandidates]
	}
	return out
}

// ForLevel keeps the words suited to a learner level, best first.
func ForLevel(words []Word, level float32) []Word {
	out := make([]Word, 0, len(words))
	for _, w := range words {
		if w.Tier == TierCommon && level >= CommonFromLevel {
			continue
		}
		out = append(out, w)
	}
	return out
}

func plainWord(s string) bool {
	if len(s) < 3 || len(s) > 40 {
		return false
	}
	for _, r := range s {
		if r < 'a' || r > 'z' {
			return false
		}
	}
	return true
}

// ChipGlossMaxRunes is the longest meaning a chip shows, in characters.
const ChipGlossMaxRunes = 28

// ChipGloss is the meaning shown beside lemma on a chip: its first two senses when
// they fit ("button" -> "cúc áo; nút bấm"), else the first. A chip showing only the
// first sense taught the wrong one: "button -> cúc áo" (a shirt button) on a phone
// channel (QA round 5 M4). A sense that only repeats the word (a loanword such as
// "chip" = "Chip") says nothing and is left out; "" when no sense is left. Same
// rules as the app's static preview (channel_vocab.dart chipGloss).
func ChipGloss(lemma, meaning string) string {
	var senses []string
	for _, part := range strings.Split(meaning, ";") {
		s := firstSense(part)
		if s == "" || strings.EqualFold(s, lemma) || slices.Contains(senses, s) {
			continue
		}
		senses = append(senses, s)
	}
	if len(senses) == 0 {
		return ""
	}
	if len(senses) > 1 {
		if two := senses[0] + "; " + senses[1]; utf8.RuneCountInString(two) <= ChipGlossMaxRunes {
			return two
		}
	}
	return chipSized(senses[0])
}

// ShortGloss returns the first meaning of a dictionary gloss ("ngân sách; dự toán" ->
// "ngân sách"), short enough for a chip.
func ShortGloss(meaning string) string { return chipSized(firstSense(meaning)) }

// firstSense is the first sense of a gloss, without a note in brackets
// ("tiền thuê (nhà)").
func firstSense(meaning string) string {
	m := strings.TrimSpace(meaning)
	if i := strings.IndexAny(m, ";,/"); i > 0 {
		m = strings.TrimSpace(m[:i])
	}
	if i := strings.Index(m, " ("); i > 0 {
		m = strings.TrimSpace(m[:i])
	}
	return m
}

func chipSized(m string) string {
	if r := []rune(m); len(r) > ChipGlossMaxRunes {
		m = strings.TrimSpace(string(r[:ChipGlossMaxRunes-1])) + "…"
	}
	return m
}
