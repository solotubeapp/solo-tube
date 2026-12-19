// Package translate turns English cues into native-language subtitle lines with an LLM.
//
// Pipeline (prompt version E, decided 2026-12-18):
//  1. Split the cues into chunks of 50. Every call gets the full transcript as context.
//  2. The first chunk is translated alone, so it fixes the voice and pronouns; the other
//     chunks then run in parallel with the first chunk's lines as a style reference.
//  3. Each item echoes its English cue. An echo that does not match the cue means the
//     model shifted lines, so the chunk is retried.
//  4. Missing ids get a targeted fill call.
//  5. An editor (meaning-check) pass reviews the whole video and returns fixes only.
package translate

import (
	"context"
	"fmt"
	"strings"
	"sync"
	"unicode"

	"golang.org/x/sync/errgroup"

	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/segment"
)

// Options configures a Translator.
type Options struct {
	Model       string
	ReviewModel string
	ChunkSize   int // default 50
	Parallel    int // concurrent chunk calls, default 3
	MaxAttempts int // per chunk, default 3
}

// Translator translates cue lists.
type Translator struct {
	LLM  llm.Client
	Opts Options
}

// Meta describes the video for the prompt.
type Meta struct {
	Title   string
	Channel string
	Style   segment.Style // cut the cues come from; "" is the short cut
}

// Line is one translated cue.
type Line struct {
	ID   int    `json:"i"`
	Text string `json:"t"`
}

// Fix is one change made by the review pass.
type Fix struct {
	ID     int    `json:"id"`
	Before string `json:"before"`
	After  string `json:"after"`
	Why    string `json:"why"`
}

// Result is a translated track plus bookkeeping for QA and cost tracking.
type Result struct {
	Lines         []Line    `json:"lines"`
	Missing       []int     `json:"missing"`
	Fixes         []Fix     `json:"fixes"`
	Model         string    `json:"model"`
	PromptVersion string    `json:"prompt_version"`
	Usage         llm.Usage `json:"usage"`
	Retries       int       `json:"retries"`
}

// New returns a Translator with defaults filled in.
func New(c llm.Client, o Options) *Translator {
	if o.ChunkSize <= 0 {
		o.ChunkSize = 50
	}
	if o.Parallel <= 0 {
		o.Parallel = 3
	}
	if o.MaxAttempts <= 0 {
		o.MaxAttempts = 3
	}
	if o.ReviewModel == "" {
		o.ReviewModel = o.Model
	}
	return &Translator{LLM: c, Opts: o}
}

// JSON schemas make the provider return well-formed arrays (free-form JSON mode
// occasionally emits unquoted strings on long outputs).
var (
	itemSchema = arrayOf(map[string]any{"id": map[string]any{"type": "INTEGER"}, "en": strType, "tr": strType}, "id", "en", "tr")
	fixSchema  = arrayOf(map[string]any{"id": map[string]any{"type": "INTEGER"}, "tr": strType, "why": strType}, "id", "tr", "why")
	strType    = map[string]any{"type": "STRING"}
)

func arrayOf(props map[string]any, order ...string) map[string]any {
	return map[string]any{"type": "ARRAY", "items": map[string]any{
		"type": "OBJECT", "properties": props, "required": order, "propertyOrdering": order,
	}}
}

type item struct {
	ID int    `json:"id"`
	EN string `json:"en"`
	TR string `json:"tr"`
}

// Translate runs the full translate + fill + review pipeline for one target language.
func (t *Translator) Translate(ctx context.Context, meta Meta, cues []segment.Cue, lang string) (Result, error) {
	res := Result{PromptVersion: PromptVersion}
	if meta.Style == segment.Long {
		res.PromptVersion = PromptVersionLong
	}
	if len(cues) == 0 {
		return res, nil
	}
	var mu sync.Mutex
	got := make(map[int]string, len(cues))
	addUsage := func(r llm.Response) {
		mu.Lock()
		res.Usage.Add(r.Usage)
		if res.Model == "" {
			res.Model = r.Model
		}
		mu.Unlock()
	}

	transcript := formatTranscript(cues)
	chunks := chunk(cues, t.Opts.ChunkSize)

	// 1. First chunk alone.
	first, retries, err := t.translateChunk(ctx, meta, lang, transcript, chunks[0], "", strictEcho, addUsage)
	if err != nil {
		return res, fmt.Errorf("translate first chunk: %w", err)
	}
	res.Retries += retries
	for id, s := range first {
		got[id] = s
	}
	style := styleReference(chunks[0], first)

	// 2. Remaining chunks in parallel.
	g, gctx := errgroup.WithContext(ctx)
	g.SetLimit(t.Opts.Parallel)
	for _, ch := range chunks[1:] {
		g.Go(func() error {
			out, r, err := t.translateChunk(gctx, meta, lang, transcript, ch, style, strictEcho, addUsage)
			if err != nil {
				return err
			}
			mu.Lock()
			res.Retries += r
			for id, s := range out {
				got[id] = s
			}
			mu.Unlock()
			return nil
		})
	}
	if err := g.Wait(); err != nil {
		return res, fmt.Errorf("translate chunks: %w", err)
	}

	// 3. Fill whatever is still missing, once.
	if miss := missingIDs(cues, got); len(miss) > 0 {
		var sub []segment.Cue
		for _, c := range cues {
			if _, ok := got[c.ID]; !ok {
				sub = append(sub, c)
			}
		}
		for _, ch := range chunk(sub, t.Opts.ChunkSize) {
			out, _, err := t.translateChunk(ctx, meta, lang, transcript, ch, style+donePairs(cues, got, ch), lenientEcho, addUsage)
			if err == nil {
				for id, s := range out {
					got[id] = s
				}
			}
		}
	}
	res.Missing = missingIDs(cues, got)

	// 4. Review (meaning check) pass; failures here never lose the translation.
	fixes, err := t.review(ctx, meta, lang, cues, got, addUsage)
	if err == nil {
		for i := range fixes {
			if old, ok := got[fixes[i].ID]; ok && strings.TrimSpace(fixes[i].After) != "" {
				fixes[i].Before = old
				got[fixes[i].ID] = strings.TrimSpace(fixes[i].After)
			}
		}
		res.Fixes = fixes
	}

	res.Lines = make([]Line, 0, len(cues))
	for _, c := range cues {
		res.Lines = append(res.Lines, Line{ID: c.ID, Text: got[c.ID]})
	}
	return res, nil
}

func (t *Translator) translateChunk(ctx context.Context, meta Meta, lang, transcript string, ch []segment.Cue, extra string,
	minEcho float64, onResp func(llm.Response)) (map[int]string, int, error) {
	name := LangName(lang)
	layout, length := styleText(meta.Style)
	system := render(render(translateSystem, map[string]string{"LAYOUT": layout, "LENGTH": length}),
		map[string]string{"LANG": name, "LANG_RULES": langRules[lang]})
	user := render(translateUser, map[string]string{
		"TITLE": meta.Title, "CHANNEL": meta.Channel, "TRANSCRIPT": transcript, "LANG": name,
		"FIRST": fmt.Sprint(ch[0].ID), "LAST": fmt.Sprint(ch[len(ch)-1].ID), "COUNT": fmt.Sprint(len(ch)),
		"DONE": extra,
	})
	want := make(map[int]string, len(ch))
	for _, c := range ch {
		want[c.ID] = c.Text
	}
	var lastErr error
	best := map[int]string{}
	for attempt := 0; attempt < t.Opts.MaxAttempts; attempt++ {
		resp, err := t.LLM.Generate(ctx, llm.Request{Model: t.Opts.Model, System: system, Prompt: user, JSON: true, Schema: itemSchema, MaxTokens: 32768})
		if err != nil {
			lastErr = err
			if ctx.Err() != nil {
				return nil, attempt, err
			}
			continue
		}
		onResp(resp)
		var items []item
		if err := llm.DecodeJSON(resp.Text, &items); err != nil {
			lastErr = fmt.Errorf("decode chunk %d-%d: %w", ch[0].ID, ch[len(ch)-1].ID, err)
			continue
		}
		out, shifted := matchItems(items, want, 0, minEcho)
		if shifted > 0 {
			// The model sometimes numbers the whole chunk off by one or two while each
			// translation still sits next to its correct English echo. The echo proves
			// which line it is, so re-key by the offset that makes every echo match.
			for _, k := range []int{-1, 1, -2, 2, -3, 3} {
				if o, sh := matchItems(items, want, k, minEcho); sh == 0 && len(o) > len(out) {
					out, shifted = o, 0
					break
				}
			}
		}
		if shifted > 0 {
			// Ids far off (a chunk numbered from 1 instead of 701): find the one offset
			// the exact echoes agree on, then check every item against it as above.
			if k, ok := inferOffset(items, ch); ok {
				if o, sh := matchItems(items, want, k, minEcho); sh == 0 && len(o) > len(out) {
					out, shifted = o, 0
				}
			}
		}
		if len(out) > len(best) {
			best = out
		}
		// Accept when no line shifted and (almost) everything came back; the fill pass handles the rest.
		if shifted == 0 && len(out) >= len(ch)-max(1, len(ch)/25) {
			return out, attempt, nil
		}
		lastErr = fmt.Errorf("chunk %d-%d: %d of %d lines, %d shifted", ch[0].ID, ch[len(ch)-1].ID, len(out), len(ch), shifted)
	}
	if len(best) > 0 {
		return best, t.Opts.MaxAttempts, nil // partial: missing ids go to the fill pass
	}
	return nil, t.Opts.MaxAttempts, lastErr
}

// matchItems keys the model's items by id+offset and keeps those whose English echo
// matches that line; it returns the kept translations and how many echoes didn't match.
func matchItems(items []item, want map[int]string, offset int, minEcho float64) (map[int]string, int) {
	out := map[int]string{}
	shifted := 0
	for _, it := range items {
		id := it.ID + offset
		en, ok := want[id]
		if !ok || strings.TrimSpace(it.TR) == "" {
			continue
		}
		if !echoSimilar(en, it.EN, minEcho) {
			shifted++
			continue
		}
		out[id] = strings.TrimSpace(it.TR)
	}
	return out, shifted
}

// inferOffset finds the constant id offset of a renumbered chunk from its echoes: only
// echoes that are long and match exactly one cue count as anchors, and 90% of them
// must agree. ok is false when there is no single offset.
func inferOffset(items []item, ch []segment.Cue) (int, bool) {
	byText := map[string][]int{}
	for _, c := range ch {
		k := letters(c.Text)
		byText[k] = append(byText[k], c.ID)
	}
	votes := map[int]int{}
	anchors := 0
	for _, it := range items {
		k := letters(it.EN)
		ids := byText[k]
		if len(k) < 8 || len(ids) != 1 {
			continue
		}
		anchors++
		votes[ids[0]-it.ID]++
	}
	best, n := 0, 0
	for k, v := range votes {
		if v > n {
			best, n = k, v
		}
	}
	if anchors < 5 || float64(n) < 0.9*float64(anchors) {
		return 0, false
	}
	return best, true
}

func (t *Translator) review(ctx context.Context, meta Meta, lang string, cues []segment.Cue, got map[int]string,
	onResp func(llm.Response)) ([]Fix, error) {
	name := LangName(lang)
	system := render(reviewSystem, map[string]string{"LANG": name})
	var fixes []Fix
	var mu sync.Mutex
	g, gctx := errgroup.WithContext(ctx)
	g.SetLimit(t.Opts.Parallel)
	for _, ch := range chunk(cues, 120) {
		g.Go(func() error {
			var sb strings.Builder
			for _, c := range ch {
				fmt.Fprintf(&sb, "%d | %s => %s\n", c.ID, c.Text, got[c.ID])
			}
			user := render(reviewUser, map[string]string{"TITLE": meta.Title, "CHANNEL": meta.Channel, "LANG": name, "PAIRS": sb.String()})
			resp, err := t.LLM.Generate(gctx, llm.Request{Model: t.Opts.ReviewModel, System: system, Prompt: user, JSON: true, Schema: fixSchema, MaxTokens: 16384})
			if err != nil {
				return err
			}
			onResp(resp)
			var out []struct {
				ID  int    `json:"id"`
				TR  string `json:"tr"`
				Why string `json:"why"`
			}
			if err := llm.DecodeJSON(resp.Text, &out); err != nil {
				return err
			}
			mu.Lock()
			for _, f := range out {
				if _, ok := got[f.ID]; ok && inChunk(ch, f.ID) {
					fixes = append(fixes, Fix{ID: f.ID, After: f.TR, Why: f.Why})
				}
			}
			mu.Unlock()
			return nil
		})
	}
	if err := g.Wait(); err != nil {
		return nil, err
	}
	return fixes, nil
}

func inChunk(ch []segment.Cue, id int) bool {
	return len(ch) > 0 && id >= ch[0].ID && id <= ch[len(ch)-1].ID
}

func formatTranscript(cues []segment.Cue) string {
	var sb strings.Builder
	for _, c := range cues {
		fmt.Fprintf(&sb, "%d | %.1f | %s\n", c.ID, c.Start, c.Text)
	}
	return sb.String()
}

func styleReference(ch []segment.Cue, got map[int]string) string {
	var sb strings.Builder
	sb.WriteString("\nThe opening was already translated like this. Keep the same voice, pronouns and terms:\n")
	n := 0
	for _, c := range ch {
		if s, ok := got[c.ID]; ok {
			fmt.Fprintf(&sb, "%d | %s => %s\n", c.ID, c.Text, s)
			if n++; n >= 25 {
				break
			}
		}
	}
	return sb.String()
}

func donePairs(cues []segment.Cue, got map[int]string, ch []segment.Cue) string {
	// Neighbouring lines that are already translated, so the filled lines join smoothly.
	lo, hi := ch[0].ID-3, ch[len(ch)-1].ID+3
	var sb strings.Builder
	sb.WriteString("\nNeighbouring lines already translated:\n")
	for _, c := range cues {
		if c.ID >= lo && c.ID <= hi {
			if s, ok := got[c.ID]; ok {
				fmt.Fprintf(&sb, "%d | %s => %s\n", c.ID, c.Text, s)
			}
		}
	}
	return sb.String()
}

func chunk(cues []segment.Cue, n int) [][]segment.Cue {
	var out [][]segment.Cue
	for i := 0; i < len(cues); i += n {
		out = append(out, cues[i:min(i+n, len(cues))])
	}
	return out
}

func missingIDs(cues []segment.Cue, got map[int]string) []int {
	var miss []int
	for _, c := range cues {
		if strings.TrimSpace(got[c.ID]) == "" {
			miss = append(miss, c.ID)
		}
	}
	return miss
}

// echoMatches reports whether the model's echo is the same English line (ignoring case,
// punctuation and spacing; small typos in the echo are tolerated).
func echoMatches(want, echo string) bool { return echoSimilar(want, echo, 0.85) }

func echoSimilar(want, echo string, min float64) bool {
	a, b := letters(want), letters(echo)
	if a == b {
		return true
	}
	if b == "" {
		return false
	}
	return similarity(a, b) >= min
}

// Echo thresholds: the main pass is strict (catches shifted lines); the fill pass asks for
// a few scattered ids only, where a shift is unlikely and a model that cleans up the echo
// (profanity, missing punctuation from STT) should not cost us the line.
const (
	strictEcho  = 0.85
	lenientEcho = 0.6
)

func letters(s string) string {
	var sb strings.Builder
	for _, r := range strings.ToLower(s) {
		if unicode.IsLetter(r) || unicode.IsDigit(r) {
			sb.WriteRune(r)
		}
	}
	return sb.String()
}

// similarity is 1 - normalised Levenshtein distance.
func similarity(a, b string) float64 {
	ra, rb := []rune(a), []rune(b)
	if len(ra) == 0 && len(rb) == 0 {
		return 1
	}
	prev := make([]int, len(rb)+1)
	cur := make([]int, len(rb)+1)
	for j := range prev {
		prev[j] = j
	}
	for i := 1; i <= len(ra); i++ {
		cur[0] = i
		for j := 1; j <= len(rb); j++ {
			cost := 1
			if ra[i-1] == rb[j-1] {
				cost = 0
			}
			cur[j] = min(prev[j]+1, cur[j-1]+1, prev[j-1]+cost)
		}
		prev, cur = cur, prev
	}
	return 1 - float64(prev[len(rb)])/float64(max(len(ra), len(rb)))
}

func render(tpl string, vars map[string]string) string {
	for k, v := range vars {
		tpl = strings.ReplaceAll(tpl, "{{"+k+"}}", v)
	}
	return tpl
}
