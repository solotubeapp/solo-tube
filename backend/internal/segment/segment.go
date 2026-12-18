// Package segment cuts a word-timed transcript into subtitle cues.
//
// Rules (from the plan, "Cắt câu"): sentence first; a cue is at most 2 lines x 42
// characters (84) and 1-5 seconds, and a cue longer than one line (TargetChars) is
// split again wherever a natural break exists, because two long lines of EN plus
// their translation are too much to read at once (Quoc, 2026-12-18); splits happen at the most natural point
// (punctuation, pauses, before conjunctions) and never right after an article,
// preposition or other word that binds to what follows. EN and translated tracks
// share cue ids, so this cut is done once per video.
package segment

import (
	"math"
	"regexp"
	"sort"
	"strings"
)

// Limits used by the cutter.
const (
	MaxChars = 84
	// TargetChars is the preferred cue length (one line). Longer cues are split at a
	// natural break (comma, clause, pause) when one exists.
	TargetChars = 40
	// minPartChars keeps a soft split from leaving a tiny fragment.
	minPartChars = 12
	// forceSplitChars: a cue this long is split even without a natural break, at
	// the best grammatical point (never after an article, preposition, ...).
	forceSplitChars = 44
	MaxDuration     = 7.0
	MinDuration     = 1.0
	MaxCPS          = 17.0 // reading speed checked by QA, not enforced while cutting
)

// Word is one transcribed word with timestamps in seconds.
type Word struct {
	W string  `json:"w"`
	S float64 `json:"s"`
	E float64 `json:"e"`
}

// Segment is an STT segment: punctuated text with coarse timestamps.
type Segment struct {
	Text         string  `json:"text"`
	S            float64 `json:"s"`
	E            float64 `json:"e"`
	AvgLogprob   float64 `json:"avg_logprob,omitempty"`
	NoSpeechProb float64 `json:"no_speech_prob,omitempty"`
}

// Cue is one subtitle line pair slot. ID starts at 1.
type Cue struct {
	ID    int     `json:"i"`
	Start float64 `json:"s"`
	End   float64 `json:"e"`
	Text  string  `json:"t"`
}

type token struct {
	t          string
	s0, s1     float64
	start, end float64
	timed      bool
}

var (
	conj = set("and", "but", "so", "because", "which", "that", "when", "if", "or", "where",
		"while", "who", "then", "until", "although", "though", "since", "unless", "as")
	// goodStart: words a new line can begin with when there is no punctuation to
	// split at; starting a line elsewhere tends to break a phrase ("southern | part").
	goodStart = set("in", "on", "at", "for", "with", "from", "by", "about", "into", "through", "over", "under",
		"after", "before", "during", "without", "between", "across", "against", "and", "but", "so", "because",
		"which", "that", "when", "if", "or", "where", "while", "who", "then", "until", "although", "though",
		"since", "unless", "as", "the", "a", "an", "to", "it", "its", "this", "these", "those", "i", "you",
		"he", "she", "we", "they", "my", "your", "our", "their", "his", "her", "not", "is", "are", "was",
		"were", "will", "would", "can", "could", "there", "what", "how", "why")
	prep = set("in", "on", "at", "for", "with", "from", "by", "about", "into", "through",
		"over", "under", "after", "before", "during", "without", "between", "across", "against")
	badEnd = set("the", "a", "an", "to", "of", "in", "on", "at", "for", "with", "my", "your",
		"his", "her", "our", "their", "its", "this", "these", "those", "is", "are",
		"was", "were", "be", "and", "or", "but", "i", "you", "we", "they", "it's",
		"i'm", "very", "more", "most", "not", "just", "from", "by", "into", "like")
	abbr = set("mr.", "mrs.", "ms.", "dr.", "st.", "vs.", "u.s.", "e.g.", "i.e.", "etc.", "no.")

	reNorm      = regexp.MustCompile(`[^a-z0-9']`)
	reSentEnd   = regexp.MustCompile(`[.?!]["')\]]*$`)
	reOrdinal   = regexp.MustCompile(`^\d+\.$`)
	reSoftPunct = regexp.MustCompile(`[,;:]$`)
	reHardEnd   = regexp.MustCompile(`[.?!]$`)
)

func set(xs ...string) map[string]bool {
	m := make(map[string]bool, len(xs))
	for _, x := range xs {
		m[x] = true
	}
	return m
}

// Norm lower-cases a token and strips everything but letters, digits and apostrophes.
func Norm(t string) string {
	return reNorm.ReplaceAllString(strings.ToLower(strings.ReplaceAll(t, "’", "'")), "")
}

// tokens takes punctuated tokens from the segments and borrows word timings from
// the word list by aligning the two sequences.
func tokens(segs []Segment, words []Word) []token {
	var toks []token
	for _, s := range segs {
		for _, t := range strings.Fields(s.Text) {
			toks = append(toks, token{t: t, s0: s.S, s1: s.E})
		}
	}
	a := make([]string, len(toks))
	for i := range toks {
		a[i] = Norm(toks[i].t)
	}
	b := make([]string, len(words))
	for i := range words {
		b[i] = Norm(words[i].W)
	}
	for _, m := range align(a, b) {
		toks[m[0]].start, toks[m[0]].end, toks[m[0]].timed = words[m[1]].S, words[m[1]].E, true
	}
	// Interpolate unmatched tokens inside their segment.
	for i := range toks {
		if toks[i].timed {
			continue
		}
		prev := toks[i].s0
		for p := i - 1; p >= 0; p-- {
			if toks[p].timed {
				prev = toks[p].end
				break
			}
		}
		next := toks[i].s1
		for p := i + 1; p < len(toks); p++ {
			if toks[p].timed {
				next = toks[p].start
				break
			}
		}
		toks[i].start, toks[i].end = prev, math.Max(prev, next)
	}
	return toks
}

// align returns index pairs (i in a, j in b) of equal, non-empty elements in order,
// using the same matching-blocks algorithm as Python's difflib.SequenceMatcher
// (autojunk disabled): recursively take the longest common run, then recurse on the
// left and right remainders.
func align(a, b []string) [][2]int {
	b2j := make(map[string][]int, len(b))
	for j, x := range b {
		if x != "" {
			b2j[x] = append(b2j[x], j)
		}
	}
	var out [][2]int
	type rng struct{ alo, ahi, blo, bhi int }
	stack := []rng{{0, len(a), 0, len(b)}}
	var blocks [][3]int // i, j, size
	for len(stack) > 0 {
		r := stack[len(stack)-1]
		stack = stack[:len(stack)-1]
		i, j, k := longestMatch(a, b2j, r.alo, r.ahi, r.blo, r.bhi)
		if k == 0 {
			continue
		}
		blocks = append(blocks, [3]int{i, j, k})
		if r.alo < i && r.blo < j {
			stack = append(stack, rng{r.alo, i, r.blo, j})
		}
		if i+k < r.ahi && j+k < r.bhi {
			stack = append(stack, rng{i + k, r.ahi, j + k, r.bhi})
		}
	}
	sort.Slice(blocks, func(x, y int) bool { return blocks[x][0] < blocks[y][0] })
	for _, bl := range blocks {
		for k := 0; k < bl[2]; k++ {
			out = append(out, [2]int{bl[0] + k, bl[1] + k})
		}
	}
	return out
}

// longestMatch finds the longest run a[i:i+k] == b[j:j+k] inside the given ranges,
// preferring the earliest i, then the earliest j (difflib semantics).
func longestMatch(a []string, b2j map[string][]int, alo, ahi, blo, bhi int) (int, int, int) {
	besti, bestj, bestk := alo, blo, 0
	j2len := map[int]int{}
	for i := alo; i < ahi; i++ {
		newj2len := map[int]int{}
		for _, j := range b2j[a[i]] {
			if j < blo {
				continue
			}
			if j >= bhi {
				break
			}
			k := j2len[j-1] + 1
			newj2len[j] = k
			if k > bestk {
				besti, bestj, bestk = i-k+1, j-k+1, k
			}
		}
		j2len = newj2len
	}
	return besti, bestj, bestk
}

func text(ts []token) string {
	parts := make([]string, len(ts))
	for i, t := range ts {
		parts[i] = t.t
	}
	return strings.Join(parts, " ")
}

func sentences(toks []token) [][]token {
	var out [][]token
	var cur []token
	for k, x := range toks {
		cur = append(cur, x)
		t := strings.ToLower(x.t)
		next := "X"
		if k+1 < len(toks) {
			next = toks[k+1].t
		}
		isAbbr := abbr[t]
		if isAbbr && (t == "u.s." || t == "etc.") && next != "" && strings.ToUpper(next[:1]) == next[:1] && strings.ToLower(next) != "i" {
			isAbbr = false // "the U.S. Then ..." ends a sentence
		}
		if reSentEnd.MatchString(x.t) && !isAbbr && !reOrdinal.MatchString(x.t) {
			out = append(out, cur)
			cur = nil
		}
	}
	if len(cur) > 0 {
		out = append(out, cur)
	}
	return out
}

func splitScore(ts []token, i int) float64 {
	left, right := text(ts[:i]), text(ts[i:])
	prev, next := ts[i-1].t, ts[i].t
	sc := -math.Abs(float64(len(left)-len(right))) / 10.0
	if reSoftPunct.MatchString(prev) || strings.HasSuffix(prev, "--") || strings.HasSuffix(prev, "—") {
		sc += 6
	}
	if conj[Norm(next)] {
		sc += 3
	}
	if prep[Norm(next)] {
		sc += 2 // "...the southern part | of modern Iraq"
	}
	if r := []rune(next); len(r) > 0 && r[0] >= 'A' && r[0] <= 'Z' && !reSoftPunct.MatchString(prev) && !strings.HasSuffix(prev, ".") {
		sc -= 3 // likely inside a name: "modern | Iraq", "New | York"
	}
	gap := ts[i].start - ts[i-1].end
	sc += math.Min(math.Max(gap, 0), 1.0) * 6
	if badEnd[Norm(prev)] {
		sc -= 6
	}
	if i < 2 || len(ts)-i < 2 {
		sc -= 8
	}
	return sc
}

func fits(ts []token) bool {
	return len(text(ts)) <= MaxChars && ts[len(ts)-1].end-ts[0].start <= MaxDuration
}

// naturalBreak reports whether splitting before ts[i] falls on a real pause in the
// speech or language: punctuation, a clause-starting conjunction or a silence.
func naturalBreak(ts []token, i int) bool {
	prev, next := ts[i-1].t, ts[i].t
	if badEnd[Norm(prev)] {
		return false
	}
	return reSoftPunct.MatchString(prev) || strings.HasSuffix(prev, "--") || strings.HasSuffix(prev, "—") ||
		conj[Norm(next)] || ts[i].start-ts[i-1].end >= 0.35
}

// softSplit returns where to split a cue that fits the hard limits but is longer
// than one line, or 0 when no natural break leaves two readable parts.
func softSplit(ts []token) int {
	if len(text(ts)) <= TargetChars {
		return 0
	}
	best, bestScore := 0, math.Inf(-1)
	for i := 1; i < len(ts); i++ {
		left, right := ts[:i], ts[i:]
		// Each part keeps at least 3 words, so a comma inside a list of adjectives
		// ("a hot, | dry landscape,") doesn't become a break.
		if len(left) < 3 || len(right) < 3 {
			continue
		}
		if !naturalBreak(ts, i) || len(text(left)) < minPartChars || len(text(right)) < minPartChars ||
			left[len(left)-1].end-left[0].start < MinDuration || right[len(right)-1].end-right[0].start < MinDuration {
			continue
		}
		if s := splitScore(ts, i); s > bestScore {
			best, bestScore = i, s
		}
	}
	if best > 0 || len(text(ts)) < forceSplitChars {
		return best
	}
	for i := 1; i < len(ts); i++ {
		left, right := ts[:i], ts[i:]
		if len(left) < 3 || len(right) < 3 || badEnd[Norm(ts[i-1].t)] || !goodStart[Norm(ts[i].t)] || len(text(left)) < minPartChars || len(text(right)) < minPartChars ||
			left[len(left)-1].end-left[0].start < MinDuration || right[len(right)-1].end-right[0].start < MinDuration {
			continue
		}
		if s := splitScore(ts, i); s > bestScore {
			best, bestScore = i, s
		}
	}
	return best
}

func split(ts []token) [][]token {
	if len(ts) < 2 {
		return [][]token{ts}
	}
	if fits(ts) {
		if i := softSplit(ts); i > 0 {
			return append(split(ts[:i]), split(ts[i:])...)
		}
		return [][]token{ts}
	}
	best, bestScore := 1, math.Inf(-1)
	for i := 1; i < len(ts); i++ {
		if s := splitScore(ts, i); s > bestScore {
			best, bestScore = i, s
		}
	}
	return append(split(ts[:best]), split(ts[best:])...)
}

func mergeShort(cues [][]token) [][]token {
	var out [][]token
	for _, c := range cues {
		if n := len(out); n > 0 {
			p := out[n-1]
			dur := p[len(p)-1].end - p[0].start
			short := dur < MinDuration || len(text(p)) < minPartChars
			// After a full stop we normally keep sentences apart, unless the previous cue is
			// too short to read at all ("Yes." "No."): then two sentences share one cue.
			tooShort := dur < MinDuration && c[0].start-p[len(p)-1].end < 1.0
			joined := append(append([]token{}, p...), c...)
			if short && fits(joined) && (tooShort || !reHardEnd.MatchString(p[len(p)-1].t)) {
				out[n-1] = joined
				continue
			}
		}
		out = append(out, c)
	}
	return out
}

func round2(x float64) float64 { return math.Round(x*100) / 100 }

// Cut turns segments + word timings into cues.
func Cut(segs []Segment, words []Word) []Cue {
	toks := tokens(segs, words)
	if len(toks) == 0 {
		return nil
	}
	var parts [][]token
	for _, s := range sentences(toks) {
		parts = append(parts, split(s)...)
	}
	parts = mergeShort(parts)
	res := make([]Cue, len(parts))
	for i, c := range parts {
		res[i] = Cue{ID: i + 1, Start: round2(c[0].start), End: round2(c[len(c)-1].end), Text: text(c)}
	}
	// Minimum duration and a small lead-out, never overlapping the next cue.
	for i := range res {
		next := res[i].End + 2
		if i+1 < len(res) {
			next = res[i+1].Start
		}
		res[i].End = round2(math.Min(math.Max(res[i].End+0.25, res[i].Start+MinDuration), next))
	}
	// A cue still under 1 s borrows time from the previous cue (Whisper sometimes squashes timings).
	for i := 1; i < len(res); i++ {
		r, p := &res[i], &res[i-1]
		if r.End-r.Start < MinDuration && p.End-p.Start > MinDuration+0.3 {
			ns := round2(math.Max(p.Start+1.0, r.End-MinDuration))
			if ns < r.Start {
				p.End, r.Start = ns, ns
			}
		}
	}
	return res
}

// Stats summarises a cue list for QA.
type Stats struct {
	Cues           int     `json:"cues"`
	MaxChars       int     `json:"max_chars"`
	OverChars      int     `json:"over_chars"`
	OverDur        int     `json:"over_duration"`
	UnderDur       int     `json:"under_duration"`
	OverCPS        int     `json:"over_cps"`
	Overlaps       int     `json:"overlaps"`
	WordsPerMinute float64 `json:"wpm"`
}

// Measure computes QA statistics for cues.
func Measure(cues []Cue) Stats {
	st := Stats{Cues: len(cues)}
	words := 0
	var speech float64
	for i, c := range cues {
		n := len([]rune(c.Text))
		if n > st.MaxChars {
			st.MaxChars = n
		}
		d := c.End - c.Start
		if n > MaxChars {
			st.OverChars++
		}
		if d > MaxDuration+0.05 {
			st.OverDur++
		}
		if d < MinDuration-0.05 {
			st.UnderDur++
		}
		if d > 0 && float64(n)/d > MaxCPS+3 { // tolerance: QA flags only clearly unreadable cues
			st.OverCPS++
		}
		if i > 0 && c.Start < cues[i-1].End-0.01 {
			st.Overlaps++
		}
		words += len(strings.Fields(c.Text))
		speech += d
	}
	if speech > 0 {
		st.WordsPerMinute = math.Round(float64(words)/(speech/60)*10) / 10
	}
	return st
}
