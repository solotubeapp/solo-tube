// Package explain is AI explain: a short explanation of one subtitle line in the
// learner's native language (meaning in context, words, phrasal verbs, idioms,
// grammar, nuance), plus follow-up questions about it.
//
// The first explanation of a line is shared by every learner (cached per video,
// line, focus word, language and prompt version, see Service); follow-ups are per
// learner. Explainer itself is storage-free so the static-preview generator can use
// it straight from snapshot files.
package explain

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"sort"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/solotubeapp/solo-tube/backend/internal/llm"
)

// Example is one English example sentence with its translation.
type Example struct {
	EN string `json:"en"`
	TR string `json:"tr"`
}

// Point is one thing worth explaining in the line.
type Point struct {
	Term    string   `json:"term"`
	Kind    string   `json:"kind"` // word | phrasal | idiom | grammar | nuance
	Explain string   `json:"explain"`
	Example *Example `json:"example,omitempty"`
}

// Answer is the first explanation of a line.
type Answer struct {
	Meaning     string   `json:"meaning"`
	Points      []Point  `json:"points"`
	Tip         string   `json:"tip"`
	Suggestions []string `json:"suggestions"`
}

// FollowupAnswer answers one follow-up question.
type FollowupAnswer struct {
	Answer      string    `json:"answer"`
	Examples    []Example `json:"examples"`
	Suggestions []string  `json:"suggestions"`
}

// Turn is an earlier follow-up in the same session.
type Turn struct {
	Question string
	Answer   FollowupAnswer
}

// Line is one subtitle cue with its translation.
type Line struct {
	ID    int     `json:"i"`
	Start float64 `json:"s"`
	End   float64 `json:"e"`
	EN    string  `json:"en"`
	TR    string  `json:"tr"`
}

// Input is the line to explain and its surroundings.
type Input struct {
	VideoID        string
	Title, Channel string
	Lines          []Line // the whole track, in order
	Index          int    // position of the line in Lines
	Focus          string // word the learner tapped, or ""
	Lang           string // learner's language
}

// Line returns the line being explained.
func (in Input) Line() Line { return in.Lines[in.Index] }

// Meta is the bookkeeping of one generation.
type Meta struct {
	Model string    `json:"model"`
	Usage llm.Usage `json:"usage"`
}

// ErrBadOutput means the model answered with something unusable after every attempt.
var ErrBadOutput = errors.New("explain: unusable model output")

// Explainer runs the LLM calls.
type Explainer struct {
	LLM         llm.Client
	Model       string
	Timeout     time.Duration // per attempt; default 25 s
	MaxAttempts int           // default 2
}

const (
	contextBefore = 4
	contextAfter  = 3
	maxPoints     = 4
	maxSuggest    = 2
	maxExamples   = 3
	// MaxQuestionRunes bounds a learner's follow-up question.
	MaxQuestionRunes = 300
)

var (
	strType     = map[string]any{"type": "STRING"}
	exampleType = object(map[string]any{"en": strType, "tr": strType}, "en", "tr")
	answerType  = object(map[string]any{
		"meaning": strType,
		"points": map[string]any{"type": "ARRAY", "items": object(map[string]any{
			"term": strType, "kind": map[string]any{"type": "STRING", "enum": []string{"word", "phrasal", "idiom", "grammar", "nuance"}},
			"explain": strType, "example": exampleType,
		}, "term", "kind", "explain")},
		"tip":         strType,
		"suggestions": map[string]any{"type": "ARRAY", "items": strType},
	}, "meaning", "points", "tip", "suggestions")
	followupType = object(map[string]any{
		"answer":      strType,
		"examples":    map[string]any{"type": "ARRAY", "items": exampleType},
		"suggestions": map[string]any{"type": "ARRAY", "items": strType},
	}, "answer", "examples", "suggestions")
)

func object(props map[string]any, required ...string) map[string]any {
	order := append(make([]string, 0, len(props)), required...)
	var rest []string
	for k := range props {
		if !contains(order, k) {
			rest = append(rest, k)
		}
	}
	sort.Strings(rest)
	order = append(order, rest...)
	return map[string]any{"type": "OBJECT", "properties": props, "required": required, "propertyOrdering": order}
}

func contains(l []string, s string) bool {
	for _, x := range l {
		if x == s {
			return true
		}
	}
	return false
}

func (e *Explainer) timeout() time.Duration {
	if e.Timeout > 0 {
		return e.Timeout
	}
	return 25 * time.Second
}

func (e *Explainer) attempts() int {
	if e.MaxAttempts > 0 {
		return e.MaxAttempts
	}
	return 2
}

// Explain generates the first explanation of in.Line().
func (e *Explainer) Explain(ctx context.Context, in Input) (Answer, Meta, error) {
	if in.Index < 0 || in.Index >= len(in.Lines) {
		return Answer{}, Meta{}, fmt.Errorf("explain: line index %d out of range", in.Index)
	}
	sys, user := BuildExplainPrompt(in)
	var a Answer
	meta, err := e.generate(ctx, sys, user, answerType, 900, func(text string) error {
		var out Answer
		if err := llm.DecodeJSON(text, &out); err != nil {
			return err
		}
		out = out.Clean()
		if err := out.Validate(); err != nil {
			return err
		}
		a = out
		return nil
	})
	return a, meta, err
}

// FollowUp answers question about in.Line() given the first explanation and the
// earlier follow-ups of the session.
func (e *Explainer) FollowUp(ctx context.Context, in Input, first Answer, history []Turn, question string) (FollowupAnswer, Meta, error) {
	if in.Index < 0 || in.Index >= len(in.Lines) {
		return FollowupAnswer{}, Meta{}, fmt.Errorf("explain: line index %d out of range", in.Index)
	}
	sys, user := BuildFollowupPrompt(in, first, history, question)
	var a FollowupAnswer
	meta, err := e.generate(ctx, sys, user, followupType, 700, func(text string) error {
		var out FollowupAnswer
		if err := llm.DecodeJSON(text, &out); err != nil {
			return err
		}
		out = out.Clean()
		if out.Answer == "" {
			return errors.New("empty answer")
		}
		a = out
		return nil
	})
	return a, meta, err
}

// generate calls the model with a per-attempt timeout and retries once more when the
// output does not parse or validate. Transport-level retries (429/5xx) happen inside
// the llm client.
func (e *Explainer) generate(ctx context.Context, sys, user string, schema map[string]any, maxTokens int, accept func(string) error) (Meta, error) {
	var meta Meta
	var lastErr error
	for attempt := 0; attempt < e.attempts(); attempt++ {
		actx, cancel := context.WithTimeout(ctx, e.timeout())
		resp, err := e.LLM.Generate(actx, llm.Request{
			Model: e.Model, System: sys, Prompt: user, JSON: true, Schema: schema,
			Temperature: 0.4, MaxTokens: maxTokens,
		})
		cancel()
		if err != nil {
			if ctx.Err() != nil {
				return meta, ctx.Err()
			}
			if errors.Is(err, llm.ErrQuotaExhausted) {
				return meta, err // no use trying again in this run
			}
			lastErr = err
			continue
		}
		meta.Model = resp.Model
		meta.Usage.Add(resp.Usage)
		if err := accept(resp.Text); err != nil {
			lastErr = fmt.Errorf("%w: %v", ErrBadOutput, err)
			continue
		}
		return meta, nil
	}
	return meta, lastErr
}

// Clean trims and bounds a parsed answer.
func (a Answer) Clean() Answer {
	a.Meaning = tidy(a.Meaning, 600)
	a.Tip = tidy(a.Tip, 400)
	pts := make([]Point, 0, len(a.Points))
	for _, p := range a.Points {
		p.Term, p.Explain, p.Kind = tidy(p.Term, 80), tidy(p.Explain, 500), strings.ToLower(strings.TrimSpace(p.Kind))
		if p.Term == "" || p.Explain == "" {
			continue
		}
		if !contains([]string{"word", "phrasal", "idiom", "grammar", "nuance"}, p.Kind) {
			p.Kind = "word"
		}
		if p.Example != nil {
			p.Example.EN, p.Example.TR = tidy(p.Example.EN, 200), tidy(p.Example.TR, 200)
			if p.Example.EN == "" {
				p.Example = nil
			}
		}
		pts = append(pts, p)
		if len(pts) == maxPoints {
			break
		}
	}
	a.Points = pts
	a.Suggestions = cleanSuggestions(a.Suggestions)
	return a
}

// Validate rejects an answer the app cannot show.
func (a Answer) Validate() error {
	if a.Meaning == "" {
		return errors.New("missing meaning")
	}
	return nil
}

// Clean trims and bounds a parsed follow-up answer.
func (f FollowupAnswer) Clean() FollowupAnswer {
	f.Answer = tidy(f.Answer, 1200)
	ex := make([]Example, 0, len(f.Examples))
	for _, x := range f.Examples {
		x.EN, x.TR = tidy(x.EN, 200), tidy(x.TR, 200)
		if x.EN != "" {
			ex = append(ex, x)
		}
		if len(ex) == maxExamples {
			break
		}
	}
	f.Examples = ex
	f.Suggestions = cleanSuggestions(f.Suggestions)
	return f
}

func cleanSuggestions(in []string) []string {
	out := make([]string, 0, maxSuggest)
	for _, s := range in {
		s = tidy(s, 60)
		if s == "" || contains(out, s) {
			continue
		}
		out = append(out, s)
		if len(out) == maxSuggest {
			break
		}
	}
	return out
}

// tidy collapses whitespace and cuts s to at most n runes.
func tidy(s string, n int) string {
	s = strings.Join(strings.Fields(s), " ")
	if utf8.RuneCountInString(s) <= n {
		return s
	}
	r := []rune(s)
	return strings.TrimSpace(string(r[:n-1])) + "…"
}

// ---------------------------------------------------------------- prompts

func fill(tpl string, kv ...string) string {
	return strings.NewReplacer(kv...).Replace(tpl)
}

func styleFor(lang string) string {
	if s, ok := langStyle[lang]; ok {
		return s
	}
	return ""
}

// transcriptContext renders the lines around the target, marking it with >>>.
func transcriptContext(in Input) string {
	lo := max(0, in.Index-contextBefore)
	hi := min(len(in.Lines)-1, in.Index+contextAfter)
	var b strings.Builder
	for i := lo; i <= hi; i++ {
		l := in.Lines[i]
		mark := "   "
		if i == in.Index {
			mark = ">>>"
		}
		tr := l.TR
		if tr == "" {
			tr = "-"
		}
		fmt.Fprintf(&b, "%s %s => %s\n", mark, oneLine(l.EN), oneLine(tr))
	}
	return strings.TrimRight(b.String(), "\n")
}

func oneLine(s string) string { return strings.Join(strings.Fields(s), " ") }

// quoteSafe keeps learner text from breaking out of its quotes in the prompt.
func quoteSafe(s string) string { return strings.ReplaceAll(oneLine(s), `"`, `'`) }

// BuildExplainPrompt returns the system and user prompts for a first explanation.
func BuildExplainPrompt(in Input) (string, string) {
	lang := LangName(in.Lang)
	sys := fill(explainSystem, "{{LANG}}", lang, "{{LANG_STYLE}}", styleFor(in.Lang))
	focus := ""
	if in.Focus != "" {
		focus = fill(focusLine, "{{WORD}}", quoteSafe(in.Focus))
	}
	user := fill(explainUser,
		"{{TITLE}}", quoteSafe(in.Title), "{{CHANNEL}}", quoteSafe(in.Channel), "{{LANG}}", lang,
		"{{CONTEXT}}", transcriptContext(in), "{{LINE}}", quoteSafe(in.Line().EN), "{{FOCUS}}", focus)
	return sys, strings.TrimRight(user, "\n")
}

// BuildFollowupPrompt returns the system and user prompts for a follow-up question.
func BuildFollowupPrompt(in Input, first Answer, history []Turn, question string) (string, string) {
	lang := LangName(in.Lang)
	sys := fill(followupSystem, "{{LANG}}", lang, "{{LANG_STYLE}}", styleFor(in.Lang))
	firstJSON, _ := json.Marshal(first)
	var h strings.Builder
	for _, t := range history {
		ans, _ := json.Marshal(t.Answer)
		fmt.Fprintf(&h, "\nEarlier question: \"%s\"\nYour answer (JSON): %s\n", quoteSafe(t.Question), ans)
	}
	user := fill(followupUser,
		"{{TITLE}}", quoteSafe(in.Title), "{{CHANNEL}}", quoteSafe(in.Channel), "{{LANG}}", lang,
		"{{CONTEXT}}", transcriptContext(in), "{{LINE}}", quoteSafe(in.Line().EN),
		"{{FIRST}}", string(firstJSON), "{{HISTORY}}", h.String(), "{{QUESTION}}", quoteSafe(question))
	return sys, user
}

// CoversFocus reports whether a sentence explanation already explains word, so a
// focused request can reuse the shared sentence answer instead of paying again.
func (a Answer) CoversFocus(word string) bool {
	w := strings.ToLower(strings.TrimSpace(word))
	if w == "" {
		return true
	}
	for _, p := range a.Points {
		for _, t := range strings.FieldsFunc(strings.ToLower(p.Term), func(r rune) bool {
			return !(r == '\'' || r == '-' || (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9'))
		}) {
			if t == w {
				return true
			}
		}
	}
	return false
}

// ---------------------------------------------------------------- batch

var batchType = map[string]any{"type": "ARRAY", "items": withID(answerType)}

func withID(obj map[string]any) map[string]any {
	props := map[string]any{"id": map[string]any{"type": "INTEGER"}}
	for k, v := range obj["properties"].(map[string]any) {
		props[k] = v
	}
	return object(props, append([]string{"id"}, obj["required"].([]string)...)...)
}

// BuildBatchPrompt returns the prompts that explain the lines at indexes (positions
// in in.Lines; in.Index and in.Focus are ignored) in one call.
func BuildBatchPrompt(in Input, indexes []int) (string, string) {
	lang := LangName(in.Lang)
	sys := fill(explainSystem, "{{LANG}}", lang, "{{LANG_STYLE}}", styleFor(in.Lang)) + batchAddendum
	lo := max(0, indexes[0]-contextBefore)
	hi := min(len(in.Lines)-1, indexes[len(indexes)-1]+contextAfter)
	var b strings.Builder
	for i := lo; i <= hi; i++ {
		l := in.Lines[i]
		tr := l.TR
		if tr == "" {
			tr = "-"
		}
		fmt.Fprintf(&b, "%d | %s => %s\n", l.ID, oneLine(l.EN), oneLine(tr))
	}
	ids := make([]string, len(indexes))
	for i, x := range indexes {
		ids[i] = fmt.Sprint(in.Lines[x].ID)
	}
	user := fill(batchUser, "{{TITLE}}", quoteSafe(in.Title), "{{CHANNEL}}", quoteSafe(in.Channel), "{{LANG}}", lang,
		"{{CONTEXT}}", strings.TrimRight(b.String(), "\n"), "{{IDS}}", strings.Join(ids, ", "))
	return sys, user
}

// ExplainMany explains several lines (indexes into in.Lines, ascending, ideally close
// together) in one call. It returns the answers it got by cue id; lines missing from
// the output or invalid are retried one by one with Explain. The error is non-nil
// when nothing could be produced, ctx ended, or the model's quota is exhausted
// (llm.ErrQuotaExhausted, with the answers got before it).
func (e *Explainer) ExplainMany(ctx context.Context, in Input, indexes []int) (map[int]Answer, Meta, error) {
	out := map[int]Answer{}
	if len(indexes) == 0 {
		return out, Meta{}, nil
	}
	want := map[int]bool{}
	for _, x := range indexes {
		if x < 0 || x >= len(in.Lines) {
			return nil, Meta{}, fmt.Errorf("explain: line index %d out of range", x)
		}
		want[in.Lines[x].ID] = true
	}
	var meta Meta
	if len(indexes) > 1 {
		sys, user := BuildBatchPrompt(in, indexes)
		m, err := e.generate(ctx, sys, user, batchType, 700*len(indexes), func(text string) error {
			var items []struct {
				ID int `json:"id"`
				Answer
			}
			if err := llm.DecodeJSON(text, &items); err != nil {
				return err
			}
			got := 0
			for _, it := range items {
				a := it.Answer.Clean()
				if !want[it.ID] || a.Validate() != nil {
					continue
				}
				if _, dup := out[it.ID]; !dup {
					out[it.ID] = a
					got++
				}
			}
			if got == 0 {
				return errors.New("no usable item")
			}
			return nil
		})
		meta.Model = m.Model
		meta.Usage.Add(m.Usage)
		if ctx.Err() != nil {
			return out, meta, ctx.Err()
		}
		if errors.Is(err, llm.ErrQuotaExhausted) {
			return out, meta, err // line-by-line calls would fail the same way
		}
	}
	var lastErr error
	for _, x := range indexes {
		if _, ok := out[in.Lines[x].ID]; ok {
			continue
		}
		one := in
		one.Index, one.Focus = x, ""
		a, m, err := e.Explain(ctx, one)
		meta.Usage.Add(m.Usage)
		if m.Model != "" {
			meta.Model = m.Model
		}
		if err != nil {
			if ctx.Err() != nil {
				return out, meta, ctx.Err()
			}
			if errors.Is(err, llm.ErrQuotaExhausted) {
				return out, meta, err
			}
			lastErr = err
			continue
		}
		out[in.Lines[x].ID] = a
	}
	if len(out) == 0 {
		return out, meta, lastErr
	}
	return out, meta, nil
}

// Explainable reports whether a line is worth explaining (pre-generation skips
// fillers like "Yeah." or "[Music]"; learners can still ask for them live).
func Explainable(en string) bool {
	words := 0
	for _, f := range strings.Fields(en) {
		for _, r := range f {
			if unicode.IsLetter(r) {
				words++
				break
			}
		}
	}
	return words >= 3
}
