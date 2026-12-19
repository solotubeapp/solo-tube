package main

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/solotubeapp/solo-tube/backend/internal/app"
	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/seasonal"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/testutil"
)

// runCtx is cli.run with a caller-supplied context.
func (c *cli) runCtx(ctx context.Context, args ...string) (int, string) {
	c.t.Helper()
	var out, errOut syncBuf
	prevOut, prevErr := stdout, stderr
	stdout, stderr = &out, &errOut
	defer func() { stdout, stderr = prevOut, prevErr }()
	code := run(ctx, args)
	return code, errOut.String()
}

func TestMainUsesStartAndExit(t *testing.T) {
	code := -1
	exit = func(c int) { code = c }
	prevArgs, prevErr := os.Args, stderr
	os.Args = []string{"stctl"}
	var errOut syncBuf
	stderr = &errOut
	t.Cleanup(func() { exit, os.Args, stderr = os.Exit, prevArgs, prevErr })
	main()
	if code != 2 || !strings.Contains(errOut.String(), "usage: stctl") {
		t.Fatalf("main: exit %d, stderr %q", code, errOut.String())
	}
}

func TestWriteJSONIndent(t *testing.T) {
	p := filepath.Join(t.TempDir(), "x.json")
	testutil.Must(t, writeJSONIndent(p, map[string]int{"a": 1}))
	if b, _ := os.ReadFile(p); string(b) != "{\n  \"a\": 1\n}\n" {
		t.Fatalf("wrote %q", b)
	}
	if writeJSONIndent(p, make(chan int)) == nil {
		t.Fatal("unencodable value written")
	}
}

func TestThemeStatusOutsideAnyWindow(t *testing.T) {
	c := newCLI(t)
	day := time.Date(2026, 1, 1, 12, 0, 0, 0, time.UTC)
	for {
		if _, ok := seasonal.ActiveAt(day); !ok {
			break
		}
		day = day.AddDate(0, 0, 1)
	}
	clock = func() time.Time { return day }
	t.Cleanup(func() { clock = time.Now })
	if out := c.ok("theme", "status"); !strings.Contains(out, "by date now: none") {
		t.Fatalf("status: %q", out)
	}
	w := seasonal.Schedule(day, 1)[0]
	clock = func() time.Time { return w.Start.Add(time.Hour) }
	if out := c.ok("theme", "status"); !strings.Contains(out, "by date now: "+w.Pack) {
		t.Fatalf("status in %s: %q", w.Pack, out)
	}
}

func TestExplainBatchCancelled(t *testing.T) {
	c := newCLI(t)
	testutil.SeedCatalog(t, c.env.Store)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	c.llm.Handle = func(r llm.Request) (llm.Response, error) {
		cancel()
		return testutil.Answer(r)
	}
	if code, e := c.runCtx(ctx, "explain-batch", "-all"); code != 1 || !strings.Contains(e, "context canceled") {
		t.Fatalf("exit %d: %q", code, e)
	}
}

func TestExplainStaticCancelled(t *testing.T) {
	c := newCLI(t)
	testutil.SeedCatalog(t, c.env.Store)
	dir := t.TempDir()
	c.ok("export-static", "-out", dir)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	gem := testutil.Gemini(t, func(r llm.Request) (llm.Response, error) {
		cancel()
		return testutil.Answer(r)
	})
	t.Setenv("GEMINI_BASE_URL", gem.URL)
	t.Setenv("EXPLAIN_MODEL", "")
	if code, e := c.runCtx(ctx, "explain-static", "-subs", filepath.Join(dir, "subs"), "-out", t.TempDir()); code != 1 || !strings.Contains(e, "context canceled") {
		t.Fatalf("exit %d: %q", code, e)
	}
}

func TestExportStaticExplainFailures(t *testing.T) {
	c := newCLI(t)
	testutil.SeedCatalog(t, c.env.Store)
	c.ok("explain-batch", "-video", "vid00000001")
	// A cached answer that does not parse.
	c.exec(`UPDATE explain_cache SET answer = '"text"' WHERE video_id = 'vid00000001'`)
	if e := c.fails(1, "export-static", "-out", t.TempDir()); !strings.Contains(e, "answer for vid00000001") {
		t.Fatalf("bad answer: %q", e)
	}
	// The video's English track is no longer published: its lines cannot be loaded.
	c.exec(`UPDATE subtitle_tracks SET status = 'draft' WHERE video_id = 'vid00000001' AND lang = 'en'`)
	c.fails(1, "export-static", "-out", t.TempDir())
}

func TestImportTranscriptStoreFailure(t *testing.T) {
	c := newCLI(t)
	testutil.SeedCatalog(t, c.env.Store)
	c.exec(`DROP TABLE transcripts CASCADE`)
	if e := c.fails(1, "import-transcript", "vid00000001", writeFile(t, "groq.json", groqJSON)); !strings.Contains(e, "transcripts") {
		t.Fatalf("store failure: %q", e)
	}
}

func TestMarkWinnerQueueDown(t *testing.T) {
	c := newCLI(t)
	ctx := context.Background()
	inner := openDeps
	openDeps = func(ctx context.Context, service string, migrate bool) (*app.Deps, error) {
		d, err := inner(ctx, service, migrate)
		if err == nil {
			testutil.Must(t, d.Pipeline.Queue.Close())
		}
		return d, err
	}
	t.Cleanup(func() { openDeps = inner })
	id := seedWinner(t, c, ctx)
	if e := c.fails(1, "channel-vote", "winner", "-id", id); !strings.Contains(e, "could not queue the crawl") {
		t.Fatalf("queue down: %q", e)
	}
}

// seedWinner stores an open suggestion with a channel id and returns its id.
func seedWinner(t *testing.T, c *cli, ctx context.Context) string {
	t.Helper()
	user := uuid.New()
	c.exec(`INSERT INTO users (id, firebase_uid) VALUES ($1, 'winner-voter')`, user)
	ch := "UCwinner0000000000000aaa"
	s, _, err := c.env.Store.SuggestChannel(ctx, store.NewSuggestion{Ref: "c:" + ch, Input: ch, ChannelID: &ch, Title: "Winner",
		Status: "open", SuggestedBy: user})
	testutil.Must(t, err)
	c.noYouTube = true
	return itoa(s.ID)
}
