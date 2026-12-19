package dict

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/redis/go-redis/v9"

	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/testutil"
)

var bg = context.Background()

// entries answers a generation request with one item per word, built by item.
func entries(item func(form string) genItem) func(llm.Request) (llm.Response, error) {
	return func(r llm.Request) (llm.Response, error) {
		var out []genItem
		for _, f := range strings.Split(strings.TrimPrefix(r.Prompt, "Words:\n"), "\n") {
			out = append(out, item(f))
		}
		b, _ := json.Marshal(out)
		return llm.Response{Text: string(b), Model: "fake-1"}, nil
	}
}

func word(f string) genItem {
	return genItem{Form: f, IsWord: true, Lemma: strings.TrimSuffix(f, "s"), Meaning: "nghĩa " + f, IPAUS: "kæt", IPAUK: ""}
}

func TestLookupGeneratesAndCachesMisses(t *testing.T) {
	env := testutil.DB(t)
	fake := &testutil.LLM{Handle: entries(func(f string) genItem {
		if f == "zzxq" {
			return genItem{Form: f}
		}
		return word(f)
	})}
	s := &Service{Store: env.Store, LLM: fake, Model: "m"}
	e, err := s.Lookup(bg, "Cats!", "vi", "u1")
	if err != nil || e.Lemma != "cat" || e.Meaning != "nghĩa cats" || e.IPAUS != "/kæt/" || e.IPAUK != "" || e.Quality != QualityLLMInflected {
		t.Fatalf("%+v %v", e, err)
	}
	// "not a word" is remembered in process (no Redis): the model is asked once.
	for range 2 {
		if _, err := s.Lookup(bg, "zzxq", "vi", "u1"); !errors.Is(err, store.ErrNotFound) {
			t.Fatal(err)
		}
	}
	if n := len(fake.Requests("")); n != 2 {
		t.Fatalf("%d model calls", n)
	}
	// A full miss cache starts over.
	s.misses = make(map[string]time.Time, 50_001)
	for i := range 50_001 {
		s.misses[string(rune(i))] = time.Now()
	}
	s.addMiss(bg, "vi|other")
	if len(s.misses) != 1 {
		t.Fatalf("%d misses kept", len(s.misses))
	}
	// A contraction keeps its own entry instead of its lemma's.
	if e, err := s.Lookup(bg, "you're", "vi", "u1"); err != nil || e.Lemma != "you're" {
		t.Fatalf("%+v %v", e, err)
	}
}

func TestGenerateFailures(t *testing.T) {
	env := testutil.DB(t)
	var calls atomic.Int32
	s := &Service{Store: env.Store, Model: "m", LLM: &testutil.LLM{Handle: func(llm.Request) (llm.Response, error) {
		calls.Add(1)
		return llm.Response{Text: "not json"}, nil
	}}}
	if err := s.Generate(bg, []string{"cat"}, "vi"); err == nil || !strings.Contains(err.Error(), "decode dictionary entries") || calls.Load() != 2 {
		t.Fatalf("%v after %d calls", err, calls.Load())
	}
	// A cancelled run stops at the first failing batch.
	ctx, cancel := context.WithCancel(bg)
	s.LLM = &testutil.LLM{Handle: func(llm.Request) (llm.Response, error) {
		cancel()
		return llm.Response{}, errors.New("aborted")
	}}
	forms := make([]string, genBatch+1)
	for i := range forms {
		forms[i] = "w"
	}
	if err := s.Generate(ctx, forms, "vi"); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	// A failed write stops the run.
	s.LLM = &testutil.LLM{Handle: entries(word)}
	restore := env.FailWrites("dictionary_entries", "INSERT OR UPDATE")
	if err := s.Generate(bg, []string{"dogs"}, "vi"); err == nil {
		t.Fatal("failed write accepted")
	}
	restore()
	s.LLM = &testutil.LLM{Handle: func(llm.Request) (llm.Response, error) { return llm.Response{}, errors.New("model down") }}
	if _, err := s.Lookup(bg, "bird", "vi", "u"); err == nil || !strings.Contains(err.Error(), "model down") {
		t.Fatal(err)
	}
	if _, err := s.Lookup(bg, "42", "vi", "u"); !errors.Is(err, ErrNotAWord) {
		t.Fatal(err)
	}
	if f := FormsInText([]string{"The cat's hat, the CAT!", "42 hat"}); strings.Join(f, ",") != "the,cat,hat" {
		t.Fatal(f)
	}
	if got := cleanIPA("  "); got != "" {
		t.Fatal(got)
	}
}

// failingDB fails the n-th QueryRow (1-based) and counts them.
type failingDB struct {
	store.DB
	at, n *atomic.Int32
}

func (d failingDB) QueryRow(ctx context.Context, sql string, args ...any) pgx.Row {
	if d.n.Add(1) == d.at.Load() {
		return errRow{}
	}
	return d.DB.QueryRow(ctx, sql, args...)
}

type errRow struct{}

func (errRow) Scan(...any) error { return errors.New("db down") }

func TestLookupStoreFailures(t *testing.T) {
	env := testutil.DB(t)
	testutil.Must(t, env.Store.SaveDictEntry(bg, store.DictEntry{Lemma: "cat", Lang: "vi", Meaning: "mèo", Source: "curated", Quality: QualityCurated}, []string{"cats"}))
	// Statements of a lookup of a word with no entry yet: LemmaOf, GetDictEntry(form),
	// then again inside the shared generation, then after it.
	for at := int32(1); ; at++ {
		var n, a atomic.Int32
		a.Store(at)
		env.Exec(`DELETE FROM dictionary_entries WHERE lemma = 'dog'`)
		s := &Service{Store: env.Store.WithDB(failingDB{DB: env.Pool, at: &a, n: &n}), Model: "m", LLM: &testutil.LLM{Handle: entries(word)}}
		_, err := s.Lookup(bg, "dog", "vi", "u")
		if n.Load() < at {
			if err != nil || at < 6 {
				t.Fatalf("clean run after %d statements: %v", n.Load(), err)
			}
			break
		}
		if err == nil || !strings.Contains(err.Error(), "db down") {
			t.Errorf("statement %d: %v", at, err)
		}
	}
	// A found lemma whose entry read fails.
	var n, a atomic.Int32
	a.Store(2)
	s := &Service{Store: env.Store.WithDB(failingDB{DB: env.Pool, at: &a, n: &n})}
	if _, err := s.Lookup(bg, "cats", "vi", "u"); err == nil {
		t.Fatal("failed entry read accepted")
	}
}

func TestBudgetWithRedis(t *testing.T) {
	env := testutil.DB(t)
	s := &Service{Store: env.Store, Model: "m", LLM: &testutil.LLM{Handle: entries(func(f string) genItem { return genItem{Form: f} })},
		Redis: env.Redis, UserDailyGen: 1}
	if _, err := s.Lookup(bg, "qqq", "vi", "u1"); !errors.Is(err, store.ErrNotFound) {
		t.Fatal(err)
	}
	if !s.isMiss(bg, "vi|qqq") {
		t.Fatal("miss not shared through Redis")
	}
	if _, err := s.Lookup(bg, "qqr", "vi", "u1"); !errors.Is(err, ErrBudget) {
		t.Fatalf("second generation for the user: %v", err)
	}
	// Default budgets.
	s2 := &Service{Store: env.Store, Redis: env.Redis}
	if err := s2.spend(bg, "u2"); err != nil {
		t.Fatal(err)
	}
	// A Redis error lets the generation through.
	opt, _ := redis.ParseURL(env.RedisURL)
	r := redis.NewClient(opt)
	defer r.Close()
	r.AddHook(testutil.FailRedis("incr", "dgen:"))
	s.Redis = r
	if err := s.spend(bg, "u1"); err != nil {
		t.Fatal(err)
	}
}
