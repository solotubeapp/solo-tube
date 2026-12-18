package httpapi

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"sync"
	"sync/atomic"
	"testing"

	"github.com/solotubeapp/solo-tube/backend/internal/llm"
)

// countingLLM counts dictionary generations.
type countingLLM struct {
	noLLM
	n atomic.Int32
}

func (c *countingLLM) Generate(ctx context.Context, r llm.Request) (llm.Response, error) {
	c.n.Add(1)
	return c.noLLM.Generate(ctx, r)
}

type lookupOut struct {
	Lemma   string `json:"lemma"`
	Meaning string `json:"meaning"`
	IPAUS   string `json:"ipa_us"`
	Error   struct {
		Code string `json:"code"`
	} `json:"error"`
}

// fillDictionary adds n known words (word00, word01, ...) so lookups need no generation.
func (e *env) fillDictionary(n int) []string {
	e.t.Helper()
	ctx := context.Background()
	var words []string
	for i := range n {
		w := fmt.Sprintf("word%c%c", 'a'+i/26, 'a'+i%26)
		words = append(words, w)
		_, err := e.st.Pool.Exec(ctx, `INSERT INTO dictionary_entries (lemma, lang, pos, ipa_us, ipa_uk, meaning, definition, tip, source, quality)
			VALUES ($1, 'vi', 'noun', '/w/', '', 'nghĩa', 'định nghĩa', '', 'test', 1) ON CONFLICT DO NOTHING`, w)
		must(e.t, err)
		_, err = e.st.Pool.Exec(ctx, `INSERT INTO word_forms (form, lemma) VALUES ($1, $1) ON CONFLICT DO NOTHING`, w)
		must(e.t, err)
	}
	return words
}

func (e *env) lookup(token, word, src string) (int, http.Header, lookupOut) {
	e.t.Helper()
	req, _ := http.NewRequest("GET", e.srv.URL+"/v1/dictionary/"+word+"?lang=vi&tz_offset=420&src="+src, nil)
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("X-Device-Id", testDevice)
	resp, err := http.DefaultClient.Do(req)
	must(e.t, err)
	defer resp.Body.Close()
	var out lookupOut
	_ = json.NewDecoder(resp.Body).Decode(&out)
	return resp.StatusCode, resp.Header, out
}

func (e *env) usedToday(token string) translationQuota {
	e.t.Helper()
	var q translationQuota
	if code := e.do("GET", "/v1/translations/quota?tz_offset=420", token, nil, &q); code != 200 {
		e.t.Fatalf("quota: %d", code)
	}
	return q
}

// Review #12: the client cannot pick a free kind of lookup, and the dictionary is not
// paid for a tap the quota refuses or for a word that fails.
func TestTranslationQuotaSources(t *testing.T) {
	e := setup(t)
	gen := &countingLLM{}
	e.api.Dict.LLM = gen
	const tok = "dev:src"
	words := e.fillDictionary(25)
	for i := range 19 {
		if code, _, _ := e.lookup(tok, words[i], "tap"); code != 200 {
			t.Fatalf("tap %d: %d", i, code)
		}
	}
	// A word that fails (not in the dictionary) costs nothing.
	if code, _, _ := e.lookup(tok, "qwertyzz", "tap"); code != 404 {
		t.Fatalf("unknown word: %d", code)
	}
	if q := e.usedToday(tok); q.Used != 19 {
		t.Fatalf("failed lookup was counted: %+v", q)
	}
	// src=ref counts like a tap.
	if code, h, out := e.lookup(tok, words[19], "ref"); code != 200 || h.Get("X-Translations-Used") != "20" || out.Meaning == "" {
		t.Fatalf("ref lookup: %d %v %+v", code, h, out)
	}
	if code, _, out := e.lookup(tok, words[20], "ref"); code != 429 || out.Error.Code != "translate_limit" {
		t.Fatalf("ref past the limit: %d %+v", code, out)
	}
	// A word already translated today is free, whatever src says.
	if code, _, out := e.lookup(tok, words[3], "ref"); code != 200 || out.Meaning == "" {
		t.Fatalf("ref of today's word: %d %+v", code, out)
	}
	// Pronunciation: free, but without the translation.
	code, h, out := e.lookup(tok, words[21], "audio")
	if code != 200 || out.Lemma != words[21] || out.IPAUS == "" || out.Meaning != "" || h.Get("X-Translations-Used") != "" {
		t.Fatalf("audio lookup: %d %v %+v", code, h, out)
	}
	if q := e.usedToday(tok); q.Used != 20 {
		t.Fatalf("audio lookup counted: %+v", q)
	}
	// Past the limit a new word is refused before the dictionary is asked.
	before := gen.n.Load()
	if code, _, _ := e.lookup(tok, "brandnewword", "tap"); code != 429 {
		t.Fatalf("over limit: %d", code)
	}
	if gen.n.Load() != before {
		t.Fatal("dictionary generated a word for a refused tap")
	}
}

// Review #18: concurrent taps of one new word past the daily limit spend one bonus.
func TestBonusSpentOncePerWord(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	const tok = "dev:bon"
	words := e.fillDictionary(22)
	for i := range 20 {
		e.lookup(tok, words[i], "tap")
	}
	uid := e.userID(tok)
	must(t, e.st.AddBonusTranslations(ctx, uid, 5))
	var wg sync.WaitGroup
	codes := make([]int, 8)
	for i := range codes {
		wg.Add(1)
		go func() {
			defer wg.Done()
			codes[i], _, _ = e.lookup(tok, words[20], "tap")
		}()
	}
	wg.Wait()
	for i, c := range codes {
		if c != 200 {
			t.Fatalf("tap %d: %d", i, c)
		}
	}
	if n, _ := e.st.BonusTranslations(ctx, uid); n != 4 {
		t.Fatalf("bonus left %d, want 4", n)
	}
	// A failed lookup gives its bonus back.
	if code, _, _ := e.lookup(tok, "qwertyzz", "tap"); code != 404 {
		t.Fatalf("unknown word: %d", code)
	}
	if n, _ := e.st.BonusTranslations(ctx, uid); n != 4 {
		t.Fatalf("failed lookup spent a bonus: %d", n)
	}
}
