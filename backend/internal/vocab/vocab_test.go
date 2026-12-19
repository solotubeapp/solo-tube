package vocab

import (
	"strings"
	"testing"
)

func TestTiers(t *testing.T) {
	for w, want := range map[string]int{"the": TierBasic, "people": TierBasic, "weather": TierCommon, "budget": TierOther, "commute": TierOther} {
		if got := TierOf(w); got != want {
			t.Errorf("TierOf(%q) = %d, want %d", w, got, want)
		}
	}
	basic := BasicWords()
	if len(basic) < 300 {
		t.Fatalf("basic list too short: %d", len(basic))
	}
	for i, w := range basic {
		if w != strings.ToLower(w) || strings.TrimSpace(w) != w {
			t.Errorf("basic word %q is not a trimmed lower-case word", w)
		}
		if i > 0 && basic[i-1] >= w {
			t.Errorf("BasicWords not sorted/unique at %q", w)
		}
	}
	// A word listed in both tiers keeps the first (tier 1) entry.
	got := parseTiers("[tier1]\nrun\n[tier2]\nrun\nwalk\n# note\n\n")
	if got["run"] != TierBasic || got["walk"] != TierCommon || len(got) != 2 {
		t.Fatalf("parseTiers = %v", got)
	}
}

func TestRank(t *testing.T) {
	stats := []Stat{
		{Lemma: "budget", Videos: 5, Hits: 40, DF: 6},
		{Lemma: "rent", Videos: 4, Hits: 20, DF: 30},
		{Lemma: "weather", Videos: 5, Hits: 30, DF: 400}, // common word, everywhere in the catalog
		{Lemma: "people", Videos: 5, Hits: 99, DF: 900},  // basic: never shown
		{Lemma: "London", Videos: 5, Hits: 50, DF: 10},   // a name
		{Lemma: "volcano", Videos: 1, Hits: 60, DF: 1},   // one video's topic
		{Lemma: "x-ray", Videos: 3, Hits: 9, DF: 2},      // not plain letters
		{Lemma: "commute", Videos: 3, Hits: 10, DF: 0},   // df not counted yet
	}
	got := Rank(stats, 5, 1000)
	var lemmas []string
	for _, w := range got {
		lemmas = append(lemmas, w.Lemma)
	}
	if strings.Join(lemmas, ",") != "budget,rent,commute,weather" {
		t.Fatalf("Rank = %v", lemmas)
	}
	if got[3].Tier != TierCommon || got[0].Tier != TierOther {
		t.Fatalf("tiers: %+v", got)
	}
	// One- or two-video channels keep words that occur in a single video.
	if one := Rank([]Stat{{Lemma: "volcano", Videos: 1, Hits: 3, DF: 1}}, 1, 10); len(one) != 1 {
		t.Fatalf("single-video channel: %+v", one)
	}
	// Ties are broken by the lemma, so the order is stable.
	tie := Rank([]Stat{{Lemma: "beta", Videos: 2, Hits: 4, DF: 2}, {Lemma: "alpha", Videos: 2, Hits: 4, DF: 2}}, 2, 10)
	if tie[0].Lemma != "alpha" {
		t.Fatalf("tie order: %+v", tie)
	}
	// At most MaxCandidates.
	var many []Stat
	for i := 0; i < 100; i++ {
		many = append(many, Stat{Lemma: "word" + strings.Repeat("z", i%30) + string(rune('a'+i%26)), Videos: 3, Hits: 3 + i, DF: 5})
	}
	if n := len(Rank(many, 3, 100)); n != MaxCandidates {
		t.Fatalf("kept %d", n)
	}
}

func TestForLevel(t *testing.T) {
	words := []Word{{Lemma: "budget", Tier: TierOther}, {Lemma: "weather", Tier: TierCommon}}
	if got := ForLevel(words, 3); len(got) != 2 {
		t.Fatalf("beginner: %+v", got)
	}
	if got := ForLevel(words, CommonFromLevel); len(got) != 1 || got[0].Lemma != "budget" {
		t.Fatalf("B1: %+v", got)
	}
}

func TestShortGloss(t *testing.T) {
	for in, want := range map[string]string{
		"ngân sách; dự toán": "ngân sách",
		"tiền thuê (nhà)":    "tiền thuê",
		"đi lại, đi làm":     "đi lại",
		"  đáng giá ":        "đáng giá",
		"một nghĩa rất rất dài không có dấu phẩy nào": "một nghĩa rất rất dài không…",
		"": "",
	} {
		if got := ShortGloss(in); got != want {
			t.Errorf("ShortGloss(%q) = %q, want %q", in, got, want)
		}
	}
	if got := ChipGloss("ram", "bộ nhớ RAM"); got != "bộ nhớ RAM" {
		t.Errorf("ChipGloss(ram) = %q", got)
	}
}

// QA round 5 M4: two senses when they fit, not only the first ("button -> cúc áo" on a
// phone channel). The app's static preview has the same cases (channel_vocab_test.dart).
func TestChipGloss(t *testing.T) {
	for _, c := range []struct{ lemma, meaning, want string }{
		{"button", "cúc áo; nút bấm", "cúc áo; nút bấm"},
		{"accent", "giọng (vùng miền); trọng âm; điểm nhấn", "giọng; trọng âm"},
		{"commute", "đi lại, đi làm", "đi lại"},
		{"bear", "mang; chịu đựng; sinh (con); con gấu", "mang; chịu đựng"},
		{"x", "một nghĩa khá dài ở đây; nghĩa thứ hai", "một nghĩa khá dài ở đây"},
		{"x", "một nghĩa rất rất dài không có dấu phẩy nào; hai", "một nghĩa rất rất dài không…"},
		{"x", "đi; đi", "đi"},
		{"chip", "Chip; vi mạch", "vi mạch"},
		{"chip", "chip", ""},
		{"x", " ; ", ""},
		{"x", "", ""},
	} {
		if got := ChipGloss(c.lemma, c.meaning); got != c.want {
			t.Errorf("ChipGloss(%q, %q) = %q, want %q", c.lemma, c.meaning, got, c.want)
		}
	}
}

func TestRankSkipsTooShortOrLong(t *testing.T) {
	got := Rank([]Stat{{Lemma: "ox", Videos: 3, Hits: 9, DF: 2}, {Lemma: strings.Repeat("a", 41), Videos: 3, Hits: 9, DF: 2}}, 3, 10)
	if len(got) != 0 {
		t.Fatalf("kept %+v", got)
	}
}
