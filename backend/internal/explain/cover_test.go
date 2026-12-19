package explain

import (
	"context"
	"encoding/json"
	"errors"
	"math"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"

	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/testutil"
)

var bg = context.Background()

// script answers every request with handle (n counts from 1).
type script struct {
	n      atomic.Int32
	handle func(n int32, r llm.Request) (llm.Response, error)
}

func (s *script) Generate(_ context.Context, r llm.Request) (llm.Response, error) {
	return s.handle(s.n.Add(1), r)
}

func (s *script) Embed(context.Context, string, []string, int) ([][]float32, error) { return nil, nil }

func text(v any) llm.Response {
	b, _ := json.Marshal(v)
	return llm.Response{Text: string(b), Model: "fake"}
}

func TestFollowUpFailures(t *testing.T) {
	in := testInput()
	e := &Explainer{LLM: &script{handle: func(n int32, _ llm.Request) (llm.Response, error) {
		if n == 1 {
			return llm.Response{Text: "not json"}, nil
		}
		return text(map[string]any{"answer": "  "}), nil
	}}}
	if _, _, err := e.FollowUp(bg, in, Answer{}, nil, "why?"); !errors.Is(err, ErrBadOutput) || !strings.Contains(err.Error(), "empty answer") {
		t.Fatal(err)
	}
	in.Index = len(in.Lines)
	if _, _, err := e.FollowUp(bg, in, Answer{}, nil, "why?"); err == nil || !strings.Contains(err.Error(), "out of range") {
		t.Fatal(err)
	}
	if styleFor("xx") != "" || LangName("xx") != "xx" {
		t.Fatal("unknown language")
	}
}

func TestExplainManyEdges(t *testing.T) {
	in := testInput()
	e := &Explainer{LLM: &script{handle: func(int32, llm.Request) (llm.Response, error) { return llm.Response{}, nil }}}
	if out, _, err := e.ExplainMany(bg, in, nil); err != nil || len(out) != 0 {
		t.Fatal(out, err)
	}
	if _, _, err := e.ExplainMany(bg, in, []int{1, 99}); err == nil || !strings.Contains(err.Error(), "out of range") {
		t.Fatal(err)
	}
	// Batch answers with nothing usable (bad JSON, then only unknown ids and empty
	// meanings) fall back to one call per line.
	var single atomic.Int32
	e.LLM = &script{handle: func(n int32, r llm.Request) (llm.Response, error) {
		switch {
		case n == 1:
			return llm.Response{Text: "[nope"}, nil
		case n == 2:
			return text([]any{answerJSON(99, "x"), map[string]any{"id": 3, "meaning": ""}}), nil
		default:
			single.Add(1)
			return text(answerJSON(0, "commute")), nil
		}
	}}
	out, _, err := e.ExplainMany(bg, in, []int{2, 4})
	if err != nil || len(out) != 2 || single.Load() != 2 {
		t.Fatalf("%v %v after %d single calls", out, err, single.Load())
	}
	// A cancelled run and an exhausted quota stop before the per-line calls.
	ctx, cancel := context.WithCancel(bg)
	e.LLM = &script{handle: func(int32, llm.Request) (llm.Response, error) {
		cancel()
		return llm.Response{}, errors.New("aborted")
	}}
	if _, _, err := e.ExplainMany(ctx, in, []int{2, 4}); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	// The same for a single line (no batch call).
	ctx, cancel = context.WithCancel(bg)
	e.LLM = &script{handle: func(int32, llm.Request) (llm.Response, error) {
		cancel()
		return llm.Response{}, errors.New("aborted")
	}}
	if _, _, err := e.ExplainMany(ctx, in, []int{2}); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	e.LLM = &script{handle: func(int32, llm.Request) (llm.Response, error) { return llm.Response{}, llm.ErrQuotaExhausted }}
	if _, _, err := e.ExplainMany(bg, in, []int{2}); !errors.Is(err, llm.ErrQuotaExhausted) {
		t.Fatal(err)
	}
	calls := &script{handle: func(int32, llm.Request) (llm.Response, error) { return llm.Response{}, llm.ErrQuotaExhausted }}
	e.LLM = calls
	if _, _, err := e.ExplainMany(bg, in, []int{2, 4}); !errors.Is(err, llm.ErrQuotaExhausted) || calls.n.Load() != 1 {
		t.Fatalf("%v after %d calls", err, calls.n.Load())
	}
}

func TestStaticFiles(t *testing.T) {
	dir := t.TempDir()
	p := filepath.Join(dir, "a", "v.vi.json")
	if err := WriteStatic(p, StaticFile{VideoID: "v"}); err != nil {
		t.Fatal(err)
	}
	if b, _ := os.ReadFile(p); !strings.Contains(string(b), `"items":[]`) {
		t.Fatalf("%s", b)
	}
	if err := WriteStatic(p, StaticFile{Items: []StaticItem{{Start: math.NaN()}}}); err == nil {
		t.Fatal("NaN start written")
	}
	// The temp file's place is taken by a directory.
	testutil.Must(t, os.MkdirAll(p+".tmp", 0o755))
	if err := WriteStatic(p, StaticFile{}); err == nil {
		t.Fatal("write over a directory")
	}
	if err := WriteStatic(filepath.Join(p, "x", "y.json"), StaticFile{}); err == nil {
		t.Fatal("directory under a file")
	}
	if _, err := LoadSubsInput(filepath.Join(dir, "missing.json"), nil); err == nil {
		t.Fatal("missing subs file")
	}
	subs := filepath.Join(dir, "s.json")
	testutil.Must(t, os.WriteFile(subs, []byte(`{"cues": []}`), 0o644))
	if _, err := LoadSubsInput(subs, nil); err == nil || !strings.Contains(err.Error(), "missing video_id or lang") {
		t.Fatal(err)
	}
	testutil.Must(t, os.WriteFile(subs, []byte(`{"videos": 1}`), 0o644))
	if _, err := CatalogTitles(subs); err == nil {
		t.Fatal("bad catalog")
	}
}

// failAt fails the at-th QueryRow (1-based) and every statement whose SQL contains
// failSQL; before runs ahead of statements whose SQL contains beforeSQL.
type failAt struct {
	store.DB
	n         *atomic.Int32
	at        int32
	failSQL   string
	beforeSQL string
	before    func()
}

var errDB = errors.New("db down")

func (d failAt) hit(sql string) bool {
	if d.beforeSQL != "" && strings.Contains(sql, d.beforeSQL) {
		d.before()
	}
	return d.failSQL != "" && strings.Contains(sql, d.failSQL)
}

func (d failAt) QueryRow(ctx context.Context, sql string, args ...any) pgx.Row {
	if d.n.Add(1) == d.at || d.hit(sql) {
		return errRow{}
	}
	return d.DB.QueryRow(ctx, sql, args...)
}

func (d failAt) Query(ctx context.Context, sql string, args ...any) (pgx.Rows, error) {
	if d.hit(sql) {
		return nil, errDB
	}
	return d.DB.Query(ctx, sql, args...)
}

func (d failAt) Exec(ctx context.Context, sql string, args ...any) (pgconn.CommandTag, error) {
	if d.hit(sql) {
		return pgconn.CommandTag{}, errDB
	}
	return d.DB.Exec(ctx, sql, args...)
}

type errRow struct{}

func (errRow) Scan(...any) error { return errDB }

func service(env *testutil.Env, db failAt) *Service {
	db.DB = env.Pool
	if db.n == nil {
		db.n = new(atomic.Int32)
	}
	return &Service{Store: env.Store.WithDB(db), Explainer: &Explainer{LLM: &fakeLLM{}, Model: "m"}}
}

func TestLoadVideoFailures(t *testing.T) {
	env := testutil.DB(t)
	testutil.SeedCatalog(t, env.Store)
	v := testutil.VideoIDs
	env.Exec(`UPDATE subtitle_tracks SET cues = '[{"i": "x"}]' WHERE video_id = $1 AND lang = 'en'`, v[1])
	env.Exec(`UPDATE subtitle_tracks SET cues = '[{"i": "x"}]' WHERE video_id = $1 AND lang = 'vi'`, v[2])
	s := service(env, failAt{})
	if _, err := s.LoadVideo(bg, v[1], "vi"); err == nil || !strings.Contains(err.Error(), "en track") {
		t.Fatal(err)
	}
	if _, err := s.LoadVideo(bg, v[2], "vi"); err == nil || !strings.Contains(err.Error(), "vi track") {
		t.Fatal(err)
	}
	if _, err := service(env, failAt{at: 3}).LoadVideo(bg, v[0], "vi"); !errors.Is(err, errDB) {
		t.Fatal(err)
	}
}

func TestFirstCacheFailures(t *testing.T) {
	env := testutil.DB(t)
	testutil.SeedCatalog(t, env.Store)
	in, err := service(env, failAt{}).LoadVideo(bg, testutil.VideoIDs[0], "vi")
	testutil.Must(t, err)
	in.Index = 0
	line := in.Line()
	key := store.ExplainKey{VideoID: in.VideoID, CueID: line.ID, Lang: "vi", PromptVersion: PromptVersion}
	corrupt := func() {
		env.Exec(`INSERT INTO explain_cache (video_id, cue_id, focus, lang, prompt_version, sentence, answer, model, usage)
			VALUES ($1, $2, '', 'vi', $3, $4, '[1]', 'm', '{}')
			ON CONFLICT (video_id, lang, prompt_version, cue_id, focus) DO UPDATE SET answer = '[1]'`, key.VideoID, key.CueID, key.PromptVersion, line.EN)
	}
	// Regression: an unreadable cached answer is replaced, not served as an error forever.
	corrupt()
	a, err := service(env, failAt{}).First(bg, in)
	if err != nil || a.Meaning == "" {
		t.Fatalf("unreadable row not regenerated: %+v %v", a, err)
	}
	if a2, err := service(env, failAt{}).First(bg, in); err != nil || a2.Meaning != a.Meaning {
		t.Fatalf("cached: %v", err)
	}
	// An answer made for an older version of the line is replaced.
	env.Exec(`UPDATE explain_cache SET sentence = 'an older line', answer = '{"meaning": "old"}'`)
	if a3, err := service(env, failAt{}).First(bg, in); err != nil || a3.Meaning == "old" {
		t.Fatalf("older line served: %+v %v", a3, err)
	}
	// Storing the new answer fails.
	env.Exec(`DELETE FROM explain_cache`)
	if _, err := service(env, failAt{failSQL: "INSERT INTO explain_cache"}).First(bg, in); !errors.Is(err, errDB) {
		t.Fatal(err)
	}
	// Reading the cache fails; the focus answer's fallback read fails.
	if _, err := service(env, failAt{at: 1}).First(bg, in); !errors.Is(err, errDB) {
		t.Fatal(err)
	}
	focus := in
	focus.Focus = "zebra"
	if _, err := service(env, failAt{at: 2}).First(bg, focus); !errors.Is(err, errDB) {
		t.Fatal(err)
	}
	// Deleting the unreadable row fails.
	corrupt()
	if _, err := service(env, failAt{failSQL: "DELETE FROM explain_cache"}).First(bg, in); !errors.Is(err, errDB) {
		t.Fatal(err)
	}
	// Another writer stores an unreadable answer for the line while ours is generated.
	env.Exec(`DELETE FROM explain_cache`)
	s := service(env, failAt{beforeSQL: "INSERT INTO explain_cache", before: corrupt})
	if _, err := s.First(bg, in); err == nil {
		t.Fatal("unreadable stored answer accepted")
	}
}

func TestBatchVideoFailures(t *testing.T) {
	env := testutil.DB(t)
	testutil.SeedCatalog(t, env.Store)
	vid := testutil.VideoIDs[0]
	if _, err := service(env, failAt{failSQL: "SELECT cue_id, sentence FROM explain_cache"}).BatchVideo(bg, vid, BatchOptions{Lang: "vi"}); !errors.Is(err, errDB) {
		t.Fatal(err)
	}
	st, err := service(env, failAt{}).BatchVideo(bg, vid, BatchOptions{Lang: "vi"})
	if err != nil || st.Generated == 0 {
		t.Fatalf("%+v %v", st, err)
	}
	// Force replaces every row; a failing delete counts the line as failed.
	var logs []string
	st, err = service(env, failAt{failSQL: "DELETE FROM explain_cache"}).BatchVideo(bg, vid, BatchOptions{Lang: "vi", Force: true,
		Logf: func(f string, a ...any) { logs = append(logs, f) }})
	if err != nil || st.Generated != 0 || st.Failed == 0 || !strings.Contains(strings.Join(logs, "\n"), "save line") {
		t.Fatalf("%+v %v %v", st, err, logs)
	}
	st, err = service(env, failAt{}).BatchVideo(bg, vid, BatchOptions{Lang: "vi", Force: true})
	if err != nil || st.Generated == 0 || st.Cached != 0 {
		t.Fatalf("forced: %+v %v", st, err)
	}
}
