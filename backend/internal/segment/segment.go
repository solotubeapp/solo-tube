// Package segment cuts a word-timed transcript into subtitle cues.
//
// Rules (plan "Cắt câu", updated by Quoc 2026-12-18): sentence first; one line per
// language (EN ~35-44 characters), cut at punctuation, before and/but/because/which
// or at a pause, never inside a phrase or right after a word that binds to what
// follows ("the | city", "part | of"); 1-7 seconds per cue; two lines only when a
// fast speaker leaves no readable shorter cut. Each sentence is cut by dynamic
// programming over all break points (cueCost + breakCost). EN and translated
// tracks share cue ids, so this cut is done once per video.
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
	// shortPartChars: pieces shorter than this pay a little per missing character.
	shortPartChars = 22
	// oneLineChars is about what fits one line on a phone at the default size.
	oneLineChars = 44
	MaxDuration  = 7.0
	MinDuration  = 1.0
	// minPartDuration is how short a piece of a split cue may be. A fast speaker says
	// a one-line cue in about 1 s; showing one line for 0.8-1 s reads better than two
	// lines for 2 s (Quoc, 2026-12-18). Display time is still padded towards
	// MinDuration when the next cue leaves room.
	minPartDuration = 0.8
	MaxCPS          = 17.0 // reading speed checked by QA, not enforced while cutting
)

// Style picks one of the two cuts every video gets (Quoc, 2026-12-19): Short is one
// line per language, for bilingual display; Long is up to two lines, for one language.
type Style string

const (
	Short Style = "short"
	Long  Style = "long"
)

// Styles lists every cut, in the order tracks are produced.
var Styles = []Style{Short, Long}

type params struct {
	target, oneLine, minPart, shortPart int
	minPartDur                          float64
}

func (st Style) params() params {
	if st == Long {
		// Two lines of about 42 characters: split only what does not fit, at a natural point.
		return params{target: 70, oneLine: MaxChars, minPart: 20, shortPart: 30, minPartDur: 1.2}
	}
	return params{target: TargetChars, oneLine: oneLineChars, minPart: minPartChars, shortPart: shortPartChars,
		minPartDur: minPartDuration}
}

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
		"were", "will", "would", "can", "could", "there", "what", "how", "why",
		"upon", "within", "around", "toward", "towards", "beyond", "among", "amongst", "throughout", "onto", "than", "rather")
	prep = set("in", "on", "at", "for", "with", "from", "by", "about", "into", "through",
		"over", "under", "after", "before", "during", "without", "between", "across", "against",
		"upon", "within", "around", "toward", "towards", "beyond", "among", "amongst", "throughout", "onto")
	badEnd = set("the", "a", "an", "to", "of", "in", "on", "at", "for", "with", "my", "your",
		"his", "her", "our", "their", "its", "this", "these", "those", "is", "are",
		"was", "were", "be", "and", "or", "but", "i", "you", "we", "they", "it's",
		"i'm", "very", "more", "most", "not", "just", "from", "by", "into", "like",
		"he", "she")
	thanHead = set("rather", "more", "less", "other", "fewer", "better", "worse")
	article  = set("a", "an", "the")
	particle = set("out", "up", "off", "down", "away", "back")
	abbr     = set("mr.", "mrs.", "ms.", "dr.", "st.", "vs.", "u.s.", "e.g.", "i.e.", "etc.", "no.")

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

// breakCost is the cost of starting a new cue at ts[i]: low at punctuation, pauses
// and clause starts, high inside a phrase, prohibitive right after a word that binds
// to what follows ("the | southern part", "rose out of | the").
func breakCost(ts []token, i int) float64 {
	prev, next := ts[i-1].t, ts[i].t
	np := Norm(next)
	c := 6.0 // every extra cue costs something: don't split for nothing
	natural := false
	if reSoftPunct.MatchString(prev) || strings.HasSuffix(prev, "--") || strings.HasSuffix(prev, "—") {
		c -= 8
		natural = true
		if i >= 2 && article[Norm(ts[i-2].t)] {
			c += 12 // a comma inside a list of adjectives: "a hot, | dry landscape"
		}
	}
	if conj[np] {
		c -= 3
		natural = true
	}
	if prep[np] {
		c -= 1.5 // "...the southern part | of modern Iraq" style breaks before a phrase
	}
	if goodStart[np] {
		c--
	}
	if gap := ts[i].start - ts[i-1].end; gap > 0 {
		c -= math.Min(gap, 1.0) * 6
		if gap >= 0.35 {
			natural = true
		}
	}
	if r := []rune(next); len(r) > 0 && r[0] >= 'A' && r[0] <= 'Z' && !reSoftPunct.MatchString(prev) && !strings.HasSuffix(prev, ".") && np != "i" {
		c += 4 // likely inside a name: "modern | Iraq", "New | York"
	}
	if np == "of" || particle[Norm(prev)] {
		c += 4 // "the southern part | of", "rose out | of": both bind tightly
	}
	if !natural && !goodStart[np] {
		c += 9 // mid-phrase
	}
	if badEnd[Norm(prev)] {
		c += 40
	}
	if np == "than" && thanHead[Norm(prev)] {
		c += 8 // "rather | than", "more | than": the comparison binds tightly
	}
	if (np == "upon" || np == "around" || np == "within") && strings.HasSuffix(Norm(prev), "ed") {
		c += 12 // used as an adverb: "agreed upon | was", "turned around | and"
	}
	if (np == "and" || np == "or" || np == "by" || np == "to") && i+1 < len(ts) && Norm(ts[i+1].t) == Norm(prev) {
		c += 15 // a fixed pair: "over | and over", "more | and more", "day | by day"
	}
	return c
}

// cueCost scores one candidate cue. whole is true when the cue is the entire
// sentence, which may be as short as it likes.
func cueCost(p params, n, chars int, dur float64, whole bool) float64 {
	c := 0.0
	switch {
	case chars > MaxChars:
		c += 1000 + float64(chars)
	case chars > p.target:
		c += float64(chars-p.target) * 0.6
		if chars > p.oneLine {
			c += 6 // wraps to a second line on a phone
		}
	}
	if !whole {
		// Each part keeps at least 3 words, so a comma inside a list of adjectives
		// ("a hot, | dry landscape,") doesn't become a break.
		if n < 3 {
			c += 12
		}
		if chars < p.minPart {
			c += 12
		}
		if chars < p.shortPart {
			// A run of short pieces reads as stutter ("channel is underpinned"): prefer
			// fewer, fuller lines when a sentence has to be split anyway.
			c += float64(p.shortPart-chars) * 0.5
		}
		if dur < p.minPartDur {
			c += 15
		}
	}
	if dur > MaxDuration {
		c += 30 + (dur-MaxDuration)*10
	}
	return c
}

// split cuts one sentence into cues by dynamic programming over all break points:
// the cheapest mix of short (one-line) cues and natural breaks wins. A sentence that
// already fits one line and the time limit is left whole.
func split(p params, ts []token) [][]token {
	n := len(ts)
	if n < 2 {
		return [][]token{ts}
	}
	// chars(a, b) = len(text(ts[a:b])) via prefix sums.
	pre := make([]int, n+1)
	for i, t := range ts {
		pre[i+1] = pre[i] + len(t.t)
	}
	chars := func(a, b int) int { return pre[b] - pre[a] + (b - a - 1) }
	dur := func(a, b int) float64 { return ts[b-1].end - ts[a].start }
	if chars(0, n) <= p.target && dur(0, n) <= MaxDuration {
		return [][]token{ts}
	}
	best := make([]float64, n+1)
	from := make([]int, n+1)
	for j := 1; j <= n; j++ {
		best[j] = math.Inf(1)
		for i := j - 1; i >= 0; i-- {
			if chars(i, j) > 2*MaxChars && i < j-1 {
				break // far past any acceptable cue; longer spans only cost more
			}
			c := best[i] + cueCost(p, j-i, chars(i, j), dur(i, j), i == 0 && j == n)
			if i > 0 {
				c += breakCost(ts, i)
			}
			if c < best[j] {
				best[j], from[j] = c, i
			}
		}
	}
	var out [][]token
	for j := n; j > 0; j = from[j] {
		out = append(out, ts[from[j]:j])
	}
	for l, r := 0, len(out)-1; l < r; l, r = l+1, r-1 {
		out[l], out[r] = out[r], out[l]
	}
	return out
}

func fits(ts []token) bool {
	return len(text(ts)) <= MaxChars && ts[len(ts)-1].end-ts[0].start <= MaxDuration
}

func mergeShort(pr params, cues [][]token) [][]token {
	var out [][]token
	for _, c := range cues {
		if n := len(out); n > 0 {
			p := out[n-1]
			dur := p[len(p)-1].end - p[0].start
			short := dur < pr.minPartDur || len(text(p)) < pr.minPart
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

// Cut turns segments + word timings into short (one-line) cues.
func Cut(segs []Segment, words []Word) []Cue { return CutStyle(segs, words, Short) }

// CutStyle turns segments + word timings into cues of the given style.
func CutStyle(segs []Segment, words []Word, style Style) []Cue {
	p := style.params()
	toks := tokens(segs, words)
	if len(toks) == 0 {
		return nil
	}
	var parts [][]token
	for _, s := range sentences(toks) {
		parts = append(parts, split(p, s)...)
	}
	parts = mergeShort(p, parts)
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
