package testutil

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"strings"
	"testing"

	"github.com/redis/go-redis/v9"

	"github.com/solotubeapp/solo-tube/backend/internal/llm"
)

// fatalTB records Fatal instead of stopping the test.
type fatalTB struct {
	testing.TB
	fatal []any
}

func (f *fatalTB) Helper()           {}
func (f *fatalTB) Fatal(args ...any) { f.fatal = args }

func TestMustAndURLs(t *testing.T) {
	tb := &fatalTB{TB: t}
	Must(tb, nil)
	Must(tb, errors.New("boom"))
	if len(tb.fatal) != 1 || tb.fatal[0].(error).Error() != "boom" {
		t.Fatalf("%v", tb.fatal)
	}
	t.Run("skips without a database", func(t *testing.T) {
		t.Setenv("TEST_DATABASE_URL", "")
		URLs(t)
		t.Fatal("not skipped")
	})
}

func TestFakeLLMDefaults(t *testing.T) {
	f := &LLM{}
	if r, err := f.Generate(context.Background(), llm.Request{System: "s"}); err != nil || r.Text != "[]" {
		t.Fatal(r, err)
	}
	if len(f.Requests("s")) != 1 || len(f.Requests("other")) != 0 {
		t.Fatal("requests")
	}
	for prompt, want := range map[string]string{
		"You pick short clips": `{"clips":[]}`,
	} {
		if r, _ := Answer(llm.Request{System: prompt}); r.Text != want {
			t.Fatalf("%s: %s", prompt, r.Text)
		}
	}
	if r, _ := Answer(llm.Request{Prompt: "The learner's question: why?"}); !strings.Contains(r.Text, `"answer"`) {
		t.Fatal(r.Text)
	}
}

func TestFakeYouTubePagesAndUnknownEndpoints(t *testing.T) {
	var ids []string
	for i := range 120 {
		ids = append(ids, fmt.Sprintf("v%03d", i))
	}
	y := &YouTube{Playlists: map[string][]string{"UU": ids}}
	c := y.Client(t)
	got, err := c.UploadIDs(context.Background(), "UU", 200)
	if err != nil || len(got) != 120 || got[119] != "v119" || y.Hits("playlistItems") != 3 {
		t.Fatalf("%d ids, %d calls, %v", len(got), y.Hits("playlistItems"), err)
	}
	resp, err := http.Get(strings.TrimSuffix(c.BaseURL, "/") + "/search")
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != 404 {
		t.Fatal(resp.StatusCode)
	}
	if atoi("1234") != 1234 {
		t.Fatal("atoi")
	}
}

func TestRedisHookPipelines(t *testing.T) {
	env := DB(t)
	opt, _ := redis.ParseURL(env.RedisURL)
	c := redis.NewClient(opt)
	defer c.Close()
	c.AddHook(FailRedis("incr", "bad:"))
	ctx := context.Background()
	pipe := c.Pipeline()
	pipe.Incr(ctx, "good:1")
	if _, err := pipe.Exec(ctx); err != nil {
		t.Fatal(err)
	}
	pipe = c.Pipeline()
	ok := pipe.Incr(ctx, "good:2")
	pipe.Incr(ctx, "bad:1")
	if _, err := pipe.Exec(ctx); !errors.Is(err, ErrRedisInjected) || !errors.Is(ok.Err(), ErrRedisInjected) {
		t.Fatalf("%v %v", err, ok.Err())
	}
	if _, err := c.Eval(ctx, "return 1", []string{"bad:x"}).Result(); err != nil {
		t.Fatal("eval is matched by its own name only:", err)
	}
}

func TestFaultHelpers(t *testing.T) {
	env := DB(t)
	ctx := context.Background()
	env.Exec(`INSERT INTO topics (id, slug, name, sort_order) VALUES (900, 'it''s', 'Quoted', 900) ON CONFLICT DO NOTHING`)
	count := func(sql string) error {
		var n int
		return env.Pool.QueryRow(ctx, sql).Scan(&n)
	}
	restore := env.FailQuery("topics", "%FROM topics WHERE id = 900%")
	if count(`SELECT count(*) FROM topics WHERE id = 900`) == nil || count(`SELECT count(*) FROM topics`) != nil {
		t.Fatal("FailQuery")
	}
	restore()
	restore = env.FailQueryAfter("topics", "%topics%", 1)
	if count(`SELECT count(*) FROM topics`) != nil || count(`SELECT count(*) FROM topics`) == nil {
		t.Fatal("FailQueryAfter")
	}
	restore()
	restore = env.FailRows("topics", "slug = "+QuoteLiteral("it's"))
	if count(`SELECT count(*) FROM topics WHERE id = 900`) == nil || count(`SELECT count(*) FROM topics WHERE id <> 900`) != nil {
		t.Fatal("FailRows")
	}
	restore()
	restore = env.FailWrites("topics", "UPDATE")
	if _, err := env.Pool.Exec(ctx, `UPDATE topics SET name = 'x' WHERE id = 900`); err == nil || count(`SELECT count(*) FROM topics`) != nil {
		t.Fatal("FailWrites")
	}
	restore()
	if _, err := env.Pool.Exec(ctx, `UPDATE topics SET name = 'x' WHERE id = 900`); err != nil {
		t.Fatal(err)
	}
}
