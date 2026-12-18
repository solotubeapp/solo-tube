// Package dict serves the tap-to-translate dictionary.
//
// Entries are looked up by lemma and native language. Curated entries (imported in
// batches) win over LLM-made ones. Words of every processed video are prefilled by the
// pipeline, so a tap is a single indexed read; an unknown word is generated once with
// the LLM, stored, and served from the database from then on.
package dict

import (
	"context"
	"errors"
	"fmt"
	"regexp"
	"strings"
	"sync"
	"time"
	"unicode"

	"github.com/redis/go-redis/v9"
	"golang.org/x/sync/singleflight"

	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/translate"
)

// Source quality levels. An entry the model wrote while looking at an inflected form
// ("countries", "said") ranks just below one written for the lemma itself, so within a
// batch, and later, the lemma's own entry wins.
const (
	QualityLLMInflected = 9
	QualityLLM          = 10
	QualityCurated      = store.QualityCurated
)

// Service resolves words to entries.
type Service struct {
	Store *store.Store
	LLM   llm.Client
	Model string
	sf    singleflight.Group

	// Redis, when set, holds the "not a word" cache and the generation budgets, shared
	// by every API instance. Without it (tests, CLI) an in-process cache is used and
	// budgets are not enforced.
	Redis *redis.Client
	// UserDailyGen caps LLM generations one user can cause per UTC day (default 40).
	UserDailyGen int64
	// GlobalDailyGen caps LLM generations across all users per UTC day (default 20000);
	// a circuit breaker so abuse can never run up an unbounded bill.
	GlobalDailyGen int64

	missMu sync.Mutex
	misses map[string]time.Time // lang|form the model said is not a word; avoids repeat calls
}

const missTTL = 7 * 24 * time.Hour

// ErrBudget is returned when a word would need generating but the user's or the
// global daily generation budget is spent.
var ErrBudget = errors.New("dictionary generation budget exhausted")

func (s *Service) isMiss(ctx context.Context, key string) bool {
	if s.Redis != nil {
		n, err := s.Redis.Exists(ctx, "dmiss:"+key).Result()
		return err == nil && n > 0
	}
	s.missMu.Lock()
	defer s.missMu.Unlock()
	t, ok := s.misses[key]
	return ok && time.Since(t) < missTTL
}

func (s *Service) addMiss(ctx context.Context, key string) {
	if s.Redis != nil {
		s.Redis.Set(ctx, "dmiss:"+key, 1, missTTL)
		return
	}
	s.missMu.Lock()
	defer s.missMu.Unlock()
	if s.misses == nil || len(s.misses) > 50_000 {
		s.misses = make(map[string]time.Time)
	}
	s.misses[key] = time.Now()
}

// spend takes one generation from the user's and the global daily budget. It fails
// closed only when a budget is known to be spent; a Redis error lets the call through.
func (s *Service) spend(ctx context.Context, userID string) error {
	if s.Redis == nil {
		return nil
	}
	day := time.Now().UTC().Format("20060102")
	userMax, globalMax := s.UserDailyGen, s.GlobalDailyGen
	if userMax <= 0 {
		userMax = 40
	}
	if globalMax <= 0 {
		globalMax = 20000
	}
	pipe := s.Redis.TxPipeline()
	u := pipe.Incr(ctx, "dgen:u:"+day+":"+userID)
	pipe.Expire(ctx, "dgen:u:"+day+":"+userID, 26*time.Hour)
	g := pipe.Incr(ctx, "dgen:g:"+day)
	pipe.Expire(ctx, "dgen:g:"+day, 26*time.Hour)
	if _, err := pipe.Exec(ctx); err != nil {
		return nil
	}
	if u.Val() > userMax || g.Val() > globalMax {
		return ErrBudget
	}
	return nil
}

// ErrNotAWord is returned for input that cannot be a dictionary word.
var ErrNotAWord = errors.New("not a word")

var reWord = regexp.MustCompile(`^[a-z][a-z'\-]{0,40}$`)

// NormalizeForm lower-cases a tapped token and strips surrounding punctuation.
func NormalizeForm(s string) string {
	s = strings.ToLower(strings.TrimSpace(strings.ReplaceAll(s, "’", "'")))
	s = strings.TrimFunc(s, func(r rune) bool { return !unicode.IsLetter(r) && !unicode.IsDigit(r) })
	s = strings.TrimSuffix(s, "'s")
	return s
}

// Lookup returns the entry for a tapped word in the user's native language. userID is
// charged when the word has to be generated.
func (s *Service) Lookup(ctx context.Context, raw, lang, userID string) (store.DictEntry, error) {
	form := NormalizeForm(raw)
	if !reWord.MatchString(form) {
		return store.DictEntry{}, ErrNotAWord
	}
	if e, ok, err := s.find(ctx, form, lang); err != nil || ok {
		return e, err
	}
	key := lang + "|" + form
	if s.isMiss(ctx, key) {
		return store.DictEntry{}, store.ErrNotFound
	}
	if err := s.spend(ctx, userID); err != nil {
		return store.DictEntry{}, err
	}
	// Generate once even if many users tap the same new word at the same moment. The
	// shared call must not die with the first caller's request, so it gets its own
	// context.
	v, err, _ := s.sf.Do(key, func() (any, error) {
		gctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 45*time.Second)
		defer cancel()
		if e, ok, err := s.find(gctx, form, lang); err != nil || ok {
			return e, err
		}
		if err := s.Generate(gctx, []string{form}, lang); err != nil {
			return store.DictEntry{}, err
		}
		e, ok, err := s.find(gctx, form, lang)
		if err == nil && !ok {
			s.addMiss(gctx, key)
			return store.DictEntry{}, store.ErrNotFound
		}
		return e, err
	})
	if err != nil {
		return store.DictEntry{}, err
	}
	return v.(store.DictEntry), nil
}

func (s *Service) find(ctx context.Context, form, lang string) (store.DictEntry, bool, error) {
	lemma, err := s.Store.LemmaOf(ctx, form)
	if err != nil {
		return store.DictEntry{}, false, err
	}
	for _, l := range []string{lemma, form} {
		if l == "" {
			continue
		}
		e, err := s.Store.GetDictEntry(ctx, l, lang)
		if err == nil {
			return e, true, nil
		}
		if !errors.Is(err, store.ErrNotFound) {
			return store.DictEntry{}, false, err
		}
	}
	return store.DictEntry{}, false, nil
}

const genSystem = `You write entries for an English learner's dictionary. The learner's native language is {{LANG}}.
For EACH input word form return one object:
- "form": the input form, unchanged
- "is_word": false if the input is not a real English word, name or common abbreviation (then leave the other fields empty)
- "lemma": dictionary form (running -> run, went -> go, children -> child). Contractions and "cannot" stay as they are (isn't -> isn't). Names, days and months keep their capital letter.
- "pos": the LEMMA's common parts of speech in English, most common first, comma separated (noun, verb, adjective, adverb, preposition, conjunction, pronoun, determiner, interjection, proper noun)
- "ipa_us" and "ipa_uk": IPA of the LEMMA (not of the input form) between slashes, General American and Received Pronunciation, with stress marks
- "meaning": the LEMMA's most common meanings in {{LANG}}, covering the parts of speech you listed, short glosses separated by "; " (max 70 characters). Translate the base word, never the input form: for "countries" give the meanings of "country", for "said" those of "say", for "biggest" those of "big". No plural, tense, -ing, comparative or negative markers.
- "definition": one short sentence in {{LANG}} explaining the LEMMA's main meaning; never describe the inflection ("plural of ...", "past tense of ...")
- "tip": one short pronunciation tip in {{LANG}} for a {{LANG}} speaker about the LEMMA: the usual mistake, a silent letter, the stressed syllable written in capitals (e.g. "Nhấn âm hai: di-SAP-pear"), or the US/UK difference (max 110 characters). It must agree with your IPA; count syllables carefully. Never invent a rule.
Output ONLY a JSON array.`

type genItem struct {
	Form       string `json:"form"`
	IsWord     bool   `json:"is_word"`
	Lemma      string `json:"lemma"`
	POS        string `json:"pos"`
	IPAUS      string `json:"ipa_us"`
	IPAUK      string `json:"ipa_uk"`
	Meaning    string `json:"meaning"`
	Definition string `json:"definition"`
	Tip        string `json:"tip"`
}

var genSchema = map[string]any{
	"type": "ARRAY",
	"items": map[string]any{
		"type": "OBJECT",
		"properties": map[string]any{
			"form": str, "is_word": map[string]any{"type": "BOOLEAN"}, "lemma": str, "pos": str, "ipa_us": str, "ipa_uk": str,
			"meaning": str, "definition": str, "tip": str,
		},
		"required":         []string{"form", "is_word", "lemma", "pos", "ipa_us", "ipa_uk", "meaning", "definition", "tip"},
		"propertyOrdering": []string{"form", "is_word", "lemma", "pos", "ipa_us", "ipa_uk", "meaning", "definition", "tip"},
	},
}

var str = map[string]any{"type": "STRING"}

// genBatch keeps batches small: accuracy of IPA and tips drops on long lists.
const genBatch = 60

// Generate creates provisional LLM entries for word forms (QualityLLM). Curated entries
// written offline (QualityCurated) always win and are never overwritten by this.
func (s *Service) Generate(ctx context.Context, forms []string, lang string) error {
	system := strings.ReplaceAll(genSystem, "{{LANG}}", translate.LangName(lang))
	var errs []error
	for start := 0; start < len(forms); start += genBatch {
		batch := forms[start:min(start+genBatch, len(forms))]
		items, model, err := s.generateBatch(ctx, system, batch)
		if err != nil {
			if ctx.Err() != nil {
				return ctx.Err()
			}
			errs = append(errs, err) // keep going: one bad batch must not block the rest
			continue
		}
		want := make(map[string]bool, len(batch))
		for _, f := range batch {
			want[f] = true
		}
		for _, it := range items {
			form := NormalizeForm(it.Form)
			lemma := strings.TrimSpace(it.Lemma)
			if !want[form] || !it.IsWord || lemma == "" || strings.TrimSpace(it.Meaning) == "" {
				continue
			}
			// A contraction ("you're", "I'd", "that'll") or "cannot" gets an entry of its own:
			// under its lemma ("you", "can") it would overwrite the entry of the plain word.
			if strings.Contains(form, "'") || form == "cannot" {
				lemma = strings.TrimSpace(it.Form)
			}
			// Keep the model's casing: it capitalises names, days and months ("Wednesday").
			e := store.DictEntry{
				Lemma: lemma, Lang: lang, POS: strings.TrimSpace(it.POS),
				IPAUS: cleanIPA(it.IPAUS), IPAUK: cleanIPA(it.IPAUK),
				Meaning: strings.TrimSpace(it.Meaning), Definition: strings.TrimSpace(it.Definition),
				Tip: strings.TrimSpace(it.Tip), Source: "llm:" + model, Quality: generatedQuality(form, lemma),
			}
			if err := s.Store.SaveDictEntry(ctx, e, []string{form, strings.ToLower(lemma)}); err != nil {
				return err
			}
		}
	}
	return errors.Join(errs...)
}

// generatedQuality ranks a generated entry: one written for an inflected form of its
// lemma ranks below one written for the lemma, so it never replaces it and is replaced
// by it.
func generatedQuality(form, lemma string) int16 {
	if strings.EqualFold(form, lemma) {
		return QualityLLM
	}
	return QualityLLMInflected
}

// generateBatch asks the model for one batch, retrying once on malformed JSON.
func (s *Service) generateBatch(ctx context.Context, system string, batch []string) ([]genItem, string, error) {
	var lastErr error
	for try := 0; try < 2; try++ {
		resp, err := s.LLM.Generate(ctx, llm.Request{Model: s.Model, System: system,
			Prompt: "Words:\n" + strings.Join(batch, "\n"), JSON: true, Schema: genSchema, MaxTokens: 32768})
		if err != nil {
			return nil, "", fmt.Errorf("generate dictionary entries: %w", err)
		}
		var items []genItem
		if lastErr = llm.DecodeJSON(resp.Text, &items); lastErr == nil {
			return items, resp.Model, nil
		}
	}
	return nil, "", fmt.Errorf("decode dictionary entries: %w", lastErr)
}

func cleanIPA(s string) string {
	s = strings.TrimSpace(s)
	if s == "" {
		return ""
	}
	s = strings.Trim(s, "/[]")
	return "/" + s + "/"
}

// FormsInText returns the distinct dictionary-eligible word forms in a text.
func FormsInText(texts []string) []string {
	seen := map[string]bool{}
	var out []string
	for _, t := range texts {
		for _, tok := range strings.Fields(t) {
			f := NormalizeForm(tok)
			if reWord.MatchString(f) && !seen[f] {
				seen[f] = true
				out = append(out, f)
			}
		}
	}
	return out
}
