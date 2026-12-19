package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/solotubeapp/solo-tube/backend/internal/app"
	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/testutil"
	"github.com/solotubeapp/solo-tube/backend/internal/translate"
)

// End-to-end tests of the operator CLI: each command runs through run() against a
// fresh database, with the model and the YouTube Data API faked.

type syncBuf struct {
	mu sync.Mutex
	b  bytes.Buffer
}

func (s *syncBuf) Write(p []byte) (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.b.Write(p)
}

func (s *syncBuf) String() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.b.String()
}

type cli struct {
	t   *testing.T
	env *testutil.Env
	yt  *testutil.YouTube
	llm *testutil.LLM
	// noYouTube leaves the API key unset (commands fall back to manual input).
	noYouTube bool
}

func newCLI(t *testing.T) *cli {
	env := testutil.DB(t)
	c := &cli{t: t, env: env, llm: &testutil.LLM{Handle: testutil.Answer},
		yt: &testutil.YouTube{Channels: map[string]testutil.YTChannel{}, Playlists: map[string][]string{}, Videos: map[string]testutil.YTVideo{}}}
	t.Setenv("APP_ENV", "dev")
	t.Setenv("DATABASE_URL", env.DBURL)
	t.Setenv("REDIS_URL", env.RedisURL)
	t.Setenv("GEMINI_API_KEY", "test-key")
	t.Setenv("YOUTUBE_API_KEY", "test-key")
	t.Setenv("LOG_LEVEL", "")
	ytClient := c.yt.Client(t)
	prev := openDeps
	openDeps = func(ctx context.Context, service string, migrate bool) (*app.Deps, error) {
		if c.noYouTube {
			os.Unsetenv("YOUTUBE_API_KEY")
		}
		d, err := app.Open(ctx, service, migrate)
		if err != nil {
			return nil, err
		}
		d.Pipeline.YT = ytClient
		d.LLM, d.Pipeline.LLM, d.Dict.LLM = c.llm, c.llm, c.llm
		d.Pipeline.Translator = translate.New(c.llm, translate.Options{Model: "fake"})
		return d, nil
	}
	t.Cleanup(func() { openDeps = prev })
	return c
}

// run executes stctl with args and returns the exit status, stdout and stderr.
func (c *cli) run(args ...string) (int, string, string) {
	c.t.Helper()
	var out, errOut syncBuf
	prevOut, prevErr := stdout, stderr
	stdout, stderr = &out, &errOut
	defer func() { stdout, stderr = prevOut, prevErr }()
	code := run(context.Background(), args)
	return code, out.String(), errOut.String()
}

// ok runs a command that must succeed and returns its stdout.
func (c *cli) ok(args ...string) string {
	c.t.Helper()
	code, out, errOut := c.run(args...)
	if code != 0 {
		c.t.Fatalf("stctl %v: exit %d\nstdout: %s\nstderr: %s", args, code, out, errOut)
	}
	return out
}

// fails runs a command that must exit with code and returns its stderr.
func (c *cli) fails(code int, args ...string) string {
	c.t.Helper()
	got, out, errOut := c.run(args...)
	if got != code {
		c.t.Fatalf("stctl %v: exit %d, want %d\nstdout: %s\nstderr: %s", args, got, code, out, errOut)
	}
	if code == 2 && !strings.HasPrefix(errOut, "usage: stctl") && !strings.Contains(errOut, "usage: stctl") {
		c.t.Fatalf("stctl %v: no usage line in %q", args, errOut)
	}
	return errOut
}

func (c *cli) exec(sql string, args ...any) {
	c.t.Helper()
	_, err := c.env.Pool.Exec(context.Background(), sql, args...)
	testutil.Must(c.t, err)
}

func (c *cli) status(id string) string {
	c.t.Helper()
	var s string
	testutil.Must(c.t, c.env.Pool.QueryRow(context.Background(), `SELECT status FROM videos WHERE id = $1`, id).Scan(&s))
	return s
}

func writeFile(t *testing.T, name, body string) string {
	t.Helper()
	p := filepath.Join(t.TempDir(), name)
	testutil.Must(t, os.WriteFile(p, []byte(body), 0o644))
	return p
}

func TestUsageErrors(t *testing.T) {
	c := newCLI(t)
	for _, args := range [][]string{
		{}, {"nope"}, {"process"}, {"crawl"}, {"crawl", "-nope"}, {"add-video"}, {"import-transcript", "x"}, {"clips"},
		{"export-static"}, {"import-pronunciation"}, {"explain-batch"}, {"explain-batch", "-video", "x", "-all"},
		{"explain-static"}, {"theme"}, {"theme", "nope"}, {"theme", "effects", "maybe"}, {"theme", "force"},
		{"theme", "playlist", "noel"}, {"theme", "playlist", "noel", "nope"}, {"theme", "playlist", "noel", "add"},
		{"theme", "playlist", "noel", "remove"}, {"theme", "export-static"}, {"theme", "force", "noel", "-bad"},
		{"channel-vote"}, {"channel-vote", "nope"}, {"channel-vote", "reject"}, {"channel-vote", "approve"},
		{"channel-vote", "board", "-x"}, {"channel-vote", "winner", "-x"}, {"channel-vote", "reject", "1", "-x"},
		{"channel-vote", "approve", "1", "-x"}, {"import-channels", "-x"}, {"export-static", "-x"},
		{"import-pronunciation", "-x"}, {"explain-batch", "-x"}, {"explain-static", "-x"}, {"theme", "export-static", "-x"},
	} {
		c.fails(2, args...)
	}
}

func TestMigrateStatusAndMaintenance(t *testing.T) {
	c := newCLI(t)
	if out := c.ok("migrate"); !strings.Contains(out, "migrations applied") {
		t.Fatalf("migrate: %q", out)
	}
	testutil.SeedCatalog(t, c.env.Store)
	if out := c.ok("status"); !strings.Contains(out, "ready") || !strings.Contains(out, "3") {
		t.Fatalf("status: %q", out)
	}
	if out := c.ok("maintenance"); !strings.Contains(out, "maintenance done") {
		t.Fatalf("maintenance: %q", out)
	}
	// Errors print "error:" and exit 1.
	c.exec(`DROP TABLE user_devices CASCADE`)
	c.fails(1, "maintenance")
	c.exec(`DROP TABLE videos CASCADE`)
	if e := c.fails(1, "status"); !strings.HasPrefix(e, "error:") {
		t.Fatalf("stderr %q", e)
	}
	// Without a reachable database nothing runs.
	t.Setenv("DATABASE_URL", "postgres://nobody@127.0.0.1:1/none?sslmode=disable&connect_timeout=1")
	c.fails(1, "status")
}

func TestImportChannelsAndCrawl(t *testing.T) {
	c := newCLI(t)
	sheet := writeFile(t, "ch.csv", `topic,rank,channel,handle,subs,channel_id
Tech,1,Tech One,@techone,1M,UCtech0000000000000000a1
TV,1,Show,@show,1M,UCtv000000000000000000a1
`)
	if out := c.ok("import-channels", "-csv", sheet); !strings.Contains(out, "imported 1 channels") || !strings.Contains(out, "1 rows of retired topics skipped") {
		t.Fatalf("import: %q", out)
	}
	c.fails(1, "import-channels", "-csv", filepath.Join(t.TempDir(), "missing.csv"))
	c.fails(1, "import-channels", "-csv", writeFile(t, "bad.csv", "topic\nTech\n"))

	const id = "UCtech0000000000000000a1"
	c.yt.Channels[id] = testutil.YTChannel{ID: id, Title: "Tech One", Uploads: "UUtech"}
	c.yt.Playlists["UUtech"] = []string{"tech0000001"}
	c.yt.Videos["tech0000001"] = testutil.YTVideo{ID: "tech0000001", ChannelID: id, Title: "AI", PublishedAt: time.Now()}
	c.ok("crawl", id)
	if s := c.status("tech0000001"); s != "queued_audio" {
		t.Fatalf("crawled video %s", s)
	}
	c.ok("crawl", "-backfill", "all")
	// A failing channel is reported and the command fails, after the others ran.
	c.yt.Fail = map[string]int{"channels": 500}
	if e := c.fails(1, "crawl", "all"); !strings.Contains(e, "crawl failed: "+id) {
		t.Fatalf("crawl failure: %q", e)
	}
	c.yt.Fail = nil
	// The import fails when the database refuses a row.
	c.exec(`ALTER TABLE channels ADD CONSTRAINT no_more CHECK (id = 'x') NOT VALID`)
	c.fails(1, "import-channels", "-csv", sheet)
	c.exec(`DROP TABLE channels CASCADE`)
	c.fails(1, "crawl", "all")
}

func TestAddVideo(t *testing.T) {
	c := newCLI(t)
	const ch = "UCnewchan00000000000000a"
	c.yt.Channels[ch] = testutil.YTChannel{ID: ch, Handle: "@newchan", Title: "New Channel", Uploads: "UUnew"}
	c.yt.Videos["addvid00001"] = testutil.YTVideo{ID: "addvid00001", ChannelID: ch, Title: "Hello", PublishedAt: time.Now()}
	if out := c.ok("add-video", "addvid00001"); !strings.Contains(out, "queued addvid00001 (Hello)") {
		t.Fatalf("add-video: %q", out)
	}
	got, err := c.env.Store.GetChannel(context.Background(), ch)
	testutil.Must(t, err)
	if got.Title != "New Channel" || got.Handle == nil || *got.Handle != "@newchan" {
		t.Fatalf("channel %+v", got)
	}
	if c.status("addvid00001") != "queued_audio" {
		t.Fatal("video not queued")
	}
	// A second video of a known channel does not resolve the channel again.
	c.yt.Videos["addvid00002"] = testutil.YTVideo{ID: "addvid00002", ChannelID: ch, Title: "Again", PublishedAt: time.Now()}
	hits := c.yt.Hits("channels")
	c.ok("add-video", "addvid00002")
	if c.yt.Hits("channels") != hits {
		t.Fatal("known channel resolved again")
	}
	// Ineligible, unknown, and API failures.
	c.yt.Videos["addshort001"] = testutil.YTVideo{ID: "addshort001", ChannelID: ch, PublishedAt: time.Now(), Duration: "PT10S"}
	if e := c.fails(1, "add-video", "addshort001"); !strings.Contains(e, "not eligible") {
		t.Fatalf("short video: %q", e)
	}
	if c.status("addshort001") != "rejected" {
		t.Fatal("ineligible video not recorded as rejected")
	}
	if e := c.fails(1, "add-video", "missing0001"); !strings.Contains(e, "not found on YouTube") {
		t.Fatalf("missing video: %q", e)
	}
	c.yt.Fail = map[string]int{"videos": 500}
	c.fails(1, "add-video", "addvid00001")
	c.yt.Fail = nil
	const ch2 = "UCnochan0000000000000000"
	c.yt.Videos["orphan00001"] = testutil.YTVideo{ID: "orphan00001", ChannelID: ch2, PublishedAt: time.Now()}
	c.fails(1, "add-video", "orphan00001") // channel not found on YouTube
	c.yt.Channels[ch2] = testutil.YTChannel{ID: ch2, Title: "No handle"}
	c.exec(`ALTER TABLE channels ADD CONSTRAINT no_more CHECK (id <> '` + ch2 + `') NOT VALID`)
	c.fails(1, "add-video", "orphan00001") // channel insert refused
	c.exec(`ALTER TABLE channels DROP CONSTRAINT no_more`)
	c.exec(`ALTER TABLE videos ADD CONSTRAINT no_queue CHECK (status <> 'queued_audio') NOT VALID`)
	c.fails(1, "add-video", "orphan00001") // queueing refused
	c.exec(`ALTER TABLE videos ADD CONSTRAINT no_insert CHECK (id <> 'addvid00003') NOT VALID`)
	c.yt.Videos["addvid00003"] = testutil.YTVideo{ID: "addvid00003", ChannelID: ch, PublishedAt: time.Now()}
	c.fails(1, "add-video", "addvid00003") // insert refused
	c.exec(`DROP TABLE channels CASCADE`)
	c.fails(1, "add-video", "addvid00003") // channel lookup fails
}

const groqJSON = `{"language":"english","duration":12,
 "words":[{"word":"Today","start":0,"end":0.4},{"word":"we","start":0.4,"end":0.6},{"word":"learn","start":0.6,"end":1},
          {"word":"about","start":1,"end":1.3},{"word":"zebras","start":1.3,"end":2}],
 "segments":[{"start":0,"end":2,"text":" Today we learn about zebras.","avg_logprob":-0.1,"no_speech_prob":0.01}]}`

func TestImportTranscriptProcessAndExport(t *testing.T) {
	c := newCLI(t)
	testutil.SeedCatalog(t, c.env.Store)
	ctx := context.Background()
	_, err := c.env.Store.UpsertVideoMeta(ctx, store.VideoMeta{ID: "imp00000001", ChannelID: testutil.ChannelID, Title: "Imported",
		PublishedAt: time.Now(), DurationSec: 120}, "discovered", "")
	testutil.Must(t, err)
	file := writeFile(t, "groq.json", groqJSON)
	if out := c.ok("import-transcript", "imp00000001", file); !strings.Contains(out, "imported transcript for imp00000001 (5 words)") {
		t.Fatalf("import: %q", out)
	}
	if e := c.fails(1, "import-transcript", "unknown0001", file); !strings.Contains(e, "stctl add-video unknown0001") {
		t.Fatalf("unknown video: %q", e)
	}
	c.fails(1, "import-transcript", "imp00000001", filepath.Join(t.TempDir(), "none.json"))
	if e := c.fails(1, "import-transcript", "imp00000001", writeFile(t, "bad.json", "{")); !strings.Contains(e, "parse") {
		t.Fatalf("bad json: %q", e)
	}
	if e := c.fails(1, "import-transcript", "imp00000001", writeFile(t, "empty.json", `{"words":[]}`)); !strings.Contains(e, "no word timestamps") {
		t.Fatalf("no words: %q", e)
	}

	c.ok("process", "imp00000001")
	if c.status("imp00000001") != "ready" {
		t.Fatalf("processed video %s", c.status("imp00000001"))
	}

	// Clips: one video, then all (seeded videos are too short: no clips, no failures).
	if out := c.ok("clips", "imp00000001"); !strings.Contains(out, "clips picked for 1 videos (0 failed)") {
		t.Fatalf("clips: %q", out)
	}
	if out := c.ok("clips", "all"); !strings.Contains(out, "clips picked for 4 videos (0 failed)") {
		t.Fatalf("clips all: %q", out)
	}
	c.fails(1, "clips", "nosubs00001")

	// AI explain answers for one video, then the static export with them.
	if out := c.ok("explain-batch", "-video", "vid00000001"); !strings.Contains(out, "2 generated") {
		t.Fatalf("explain-batch: %q", out)
	}
	if out := c.ok("explain-batch", "-all"); !strings.Contains(out, "total (4 videos") {
		t.Fatalf("explain-batch -all: %q", out)
	}
	dir := t.TempDir()
	out := c.ok("export-static", "-out", dir)
	if !strings.Contains(out, "exported 4 videos") || !strings.Contains(out, "AI explain answers") {
		t.Fatalf("export: %q", out)
	}
	for _, f := range []string{"catalog.json", "clips.json", "dict.vi.json", "subs/vid00000001.vi.json", "explain/vid00000001.vi.json"} {
		if _, err := os.Stat(filepath.Join(dir, f)); err != nil {
			t.Errorf("export missing %s: %v", f, err)
		}
	}
	var subs struct {
		Cues []struct{ EN, TR string } `json:"cues"`
	}
	b, _ := os.ReadFile(filepath.Join(dir, "subs/vid00000001.vi.json"))
	testutil.Must(t, json.Unmarshal(b, &subs))
	if len(subs.Cues) != 2 || subs.Cues[0].TR != "Chào ngựa vằn." {
		t.Fatalf("merged subtitles %+v", subs)
	}

	// The explain-static command regenerates answers from those snapshot files (no
	// database), against a fake Gemini endpoint.
	gem := testutil.Gemini(t, testutil.Answer)
	t.Setenv("GEMINI_BASE_URL", gem.URL)
	t.Setenv("EXPLAIN_MODEL", "")
	outDir := t.TempDir()
	if out := c.ok("explain-static", "-subs", filepath.Join(dir, "subs"), "-out", outDir, "-video", "vid00000001"); !strings.Contains(out, "total (1 videos") {
		t.Fatalf("explain-static: %q", out)
	}
	if _, err := os.Stat(filepath.Join(outDir, "vid00000001.vi.json")); err != nil {
		t.Fatalf("explain-static output: %v", err)
	}
	// Without a catalog it still works (titles are optional); a broken subtitle file is reported.
	testutil.Must(t, os.WriteFile(filepath.Join(dir, "subs", "broken00001.vi.json"), []byte("{"), 0o644))
	testutil.Must(t, os.Remove(filepath.Join(dir, "catalog.json")))
	if e := c.fails(1, "explain-static", "-subs", filepath.Join(dir, "subs"), "-out", t.TempDir()); !strings.Contains(e, "broken00001") {
		t.Fatalf("broken file: %q", e)
	}
	c.fails(1, "explain-static", "-subs", filepath.Join(t.TempDir(), "none"), "-out", outDir)
	// A daily quota stops the run early with a hint.
	quota := testutil.Gemini(t, func(llm.Request) (llm.Response, error) { return llm.Response{}, testutil.GeminiDailyQuota })
	t.Setenv("GEMINI_BASE_URL", quota.URL)
	if e := c.fails(1, "explain-static", "-subs", filepath.Join(dir, "subs"), "-out", t.TempDir(), "-video", "vid00000002"); !strings.Contains(e, "stopped early") {
		t.Fatalf("quota: %q", e)
	}
	t.Setenv("GEMINI_API_KEY", "")
	if e := c.fails(1, "explain-static", "-subs", dir, "-out", outDir); !strings.Contains(e, "GEMINI_API_KEY") {
		t.Fatalf("no key: %q", e)
	}
	if e := c.fails(1, "explain-batch", "-all"); !strings.Contains(e, "GEMINI_API_KEY") {
		t.Fatalf("no key: %q", e)
	}
}

func TestExplainBatchFailures(t *testing.T) {
	c := newCLI(t)
	testutil.SeedCatalog(t, c.env.Store)
	// A per-day quota error from the model ends the run with the resume hint.
	c.llm.Handle = func(llm.Request) (llm.Response, error) {
		return llm.Response{}, llm.ErrQuotaExhausted
	}
	if e := c.fails(1, "explain-batch", "-all"); !strings.Contains(e, "stopped early") {
		t.Fatalf("quota: %q", e)
	}
	// Lines the model fails on are counted, not fatal: a later run retries them.
	c.llm.Handle = func(llm.Request) (llm.Response, error) { return llm.Response{}, errors.New("model down") }
	if out := c.ok("explain-batch", "-video", "vid00000001", "-batch", "1", "-concurrency", "1"); !strings.Contains(out, "0 generated, 2 failed") {
		t.Fatalf("failed lines: %q", out)
	}
	if e := c.fails(1, "explain-batch", "-video", "nope0000001"); !strings.Contains(e, "nope0000001") {
		t.Fatalf("unknown video: %q", e)
	}
	c.exec(`DROP TABLE videos CASCADE`)
	c.fails(1, "explain-batch", "-all")
}

func TestExportStaticFailures(t *testing.T) {
	c := newCLI(t)
	testutil.SeedCatalog(t, c.env.Store)
	// The output directory cannot be created.
	blocker := writeFile(t, "file", "x")
	c.fails(1, "export-static", "-out", blocker)
	// A translation track that does not parse, then an English one.
	c.exec(`UPDATE subtitle_tracks SET cues = '[{"i":"x"}]' WHERE video_id = 'vid00000001' AND lang = 'vi'`)
	c.fails(1, "export-static", "-out", t.TempDir())
	c.exec(`UPDATE subtitle_tracks SET cues = '[{"i":"x"}]' WHERE video_id = 'vid00000001' AND lang = 'en'`)
	c.fails(1, "export-static", "-out", t.TempDir())
	c.exec(`DELETE FROM subtitle_tracks WHERE video_id = 'vid00000001' AND lang = 'en'`)
	if e := c.fails(1, "export-static", "-out", t.TempDir()); !strings.Contains(e, "en track") {
		t.Fatalf("missing track: %q", e)
	}
	c.exec(`DELETE FROM videos WHERE id = 'vid00000001'`)
	// Explain cache, clips, dictionary and catalog failures.
	for _, table := range []string{"explain_cache", "clips", "dictionary_entries", "videos"} {
		c.exec(`ALTER TABLE ` + table + ` RENAME TO ` + table + `_gone`)
		c.fails(1, "export-static", "-out", t.TempDir())
		c.exec(`ALTER TABLE ` + table + `_gone RENAME TO ` + table)
	}
	// The explain file of a video cannot be written.
	ctx := context.Background()
	c.llm.Handle = testutil.Answer
	c.ok("explain-batch", "-video", "vid00000002")
	dir := t.TempDir()
	testutil.Must(t, os.WriteFile(filepath.Join(dir, "explain"), []byte("x"), 0o644))
	c.fails(1, "export-static", "-out", dir)
	_ = ctx
	if writeJSON(filepath.Join(t.TempDir(), "x.json"), map[string]any{"bad": make(chan int)}) == nil {
		t.Fatal("unencodable value written")
	}
}

func TestImportPronunciation(t *testing.T) {
	c := newCLI(t)
	ctx := context.Background()
	testutil.Must(t, c.env.Store.SaveDictEntry(ctx, store.DictEntry{Lemma: "zebra", Lang: "vi", Meaning: "ngựa vằn", Source: "test", Quality: 50}, []string{"zebra"}))
	if out := c.ok("import-pronunciation", "-tips", "testdata/tips.jsonl", "-dry-run"); !strings.Contains(out, "dry run: 2 entries") {
		t.Fatalf("dry run: %q", out)
	}
	out := c.ok("import-pronunciation", "-tips", "testdata/tips.jsonl", "-manifest", "testdata/manifest.json", "-base-url", "https://cdn.example/a")
	if !strings.Contains(out, "updated 1 vi dictionary entries") || !strings.Contains(out, "have no vi entry (skipped)") {
		t.Fatalf("import: %q", out)
	}
	c.fails(1, "import-pronunciation", "-tips", "testdata/none.jsonl")
	c.exec(`DROP TABLE dictionary_entries CASCADE`)
	c.fails(1, "import-pronunciation", "-tips", "testdata/tips.jsonl")
}

func TestThemeCommands(t *testing.T) {
	c := newCLI(t)
	testutil.SeedCatalog(t, c.env.Store)
	if out := c.ok("theme", "status"); !strings.Contains(out, "UPCOMING") || !strings.Contains(out, "enabled=true") {
		t.Fatalf("status: %q", out)
	}
	c.ok("theme", "off")
	c.ok("theme", "effects", "off")
	cfg, err := c.env.Store.GetSeasonalConfig(context.Background())
	testutil.Must(t, err)
	if cfg.Enabled || cfg.EffectsEnabled {
		t.Fatalf("switches not saved: %+v", cfg)
	}
	c.ok("theme", "on")
	c.ok("theme", "effects", "on")
	if out := c.ok("theme", "force", "tet", "-for", "72h"); !strings.Contains(out, "forcing tet until 20") {
		t.Fatalf("force: %q", out)
	}
	if out := c.ok("theme", "status"); !strings.Contains(out, "forced: tet until") {
		t.Fatalf("status after force: %q", out)
	}
	if out := c.ok("theme", "force", "noel", "-until", "2030-01-01T00:00:00+07:00"); !strings.Contains(out, "2030-01-01") {
		t.Fatalf("force until: %q", out)
	}
	if out := c.ok("theme", "force", "halloween"); !strings.Contains(out, "until cleared") {
		t.Fatalf("force without end: %q", out)
	}
	c.fails(1, "theme", "force", "noel", "-until", "tomorrow")
	if e := c.fails(1, "theme", "force", "easter"); !strings.Contains(e, "unknown pack") {
		t.Fatalf("unknown pack: %q", e)
	}
	c.ok("theme", "auto")

	c.ok("theme", "playlist", "tet", "add", "vid00000001", "vid00000002")
	if out := c.ok("theme", "playlist", "tet", "list"); !strings.Contains(out, " 1  vid00000001") || !strings.Contains(out, " 2  vid00000002") {
		t.Fatalf("list: %q", out)
	}
	if e := c.fails(1, "theme", "playlist", "tet", "add", "nope0000001"); !strings.Contains(e, "unknown video id") {
		t.Fatalf("unknown video: %q", e)
	}
	c.ok("theme", "playlist", "tet", "remove", "vid00000001")
	c.ok("theme", "playlist", "tet", "clear")
	if out := c.ok("theme", "playlist", "tet", "list"); out != "" {
		t.Fatalf("cleared playlist lists %q", out)
	}
	c.fails(1, "theme", "playlist", "easter", "list")

	// Static export (no database).
	file := filepath.Join(t.TempDir(), "theme.json")
	if out := c.ok("theme", "export-static", "-out", file, "-windows", "3", "-from", "2027-01-01", "-video-ids", "a, b,,"); !strings.Contains(out, "wrote 3 windows") {
		t.Fatalf("export: %q", out)
	}
	var doc staticTheme
	b, _ := os.ReadFile(file)
	testutil.Must(t, json.Unmarshal(b, &doc))
	if len(doc.Packs) != 3 || len(doc.Packs[0].Playlist.VideoIDs) != 2 || !doc.Packs[0].Playlist.Sample {
		t.Fatalf("theme.json %+v", doc)
	}
	c.fails(1, "theme", "export-static", "-out", file, "-from", "soon")
	c.fails(1, "theme", "export-static", "-out", filepath.Join(file, "sub", "x.json"))

	// Database failures.
	c.exec(`DROP TABLE seasonal_playlist_items CASCADE`)
	c.fails(1, "theme", "status")
	c.fails(1, "theme", "playlist", "tet", "list")
	c.fails(1, "theme", "playlist", "tet", "clear")
	c.exec(`DROP TABLE seasonal_config CASCADE`)
	for _, args := range [][]string{{"theme", "status"}, {"theme", "on"}, {"theme", "effects", "on"}, {"theme", "force", "tet"}, {"theme", "auto"}} {
		c.fails(1, args...)
	}
}

func TestChannelVoteCommands(t *testing.T) {
	c := newCLI(t)
	ctx := context.Background()
	st := c.env.Store
	user := uuid.New()
	c.exec(`INSERT INTO users (id, firebase_uid) VALUES ($1, 'voter')`, user)
	pending, _, err := st.SuggestChannel(ctx, store.NewSuggestion{Ref: "h:@pending", Input: "@pending", Status: "pending_review", SuggestedBy: user})
	testutil.Must(t, err)
	const chID = "UCvetted00000000000000aa"
	c.yt.Channels[chID] = testutil.YTChannel{ID: chID, Handle: "@vetted", Title: "Vetted", Uploads: "UUvet", Subscribers: 5000, Videos: 2}
	c.yt.Channels["@pending"] = c.yt.Channels[chID]
	c.yt.Channels["@vetted"] = c.yt.Channels[chID]
	c.yt.Playlists["UUvet"] = []string{"vet00000001", "vet00000002"}
	for _, id := range c.yt.Playlists["UUvet"] {
		c.yt.Videos[id] = testutil.YTVideo{ID: id, ChannelID: chID, PublishedAt: time.Now()}
	}

	if out := c.ok("channel-vote", "pending"); !strings.Contains(out, "@pending") || !strings.Contains(out, "pending_review") {
		t.Fatalf("pending: %q", out)
	}
	idStr := itoa(pending.ID)
	if out := c.ok("channel-vote", "approve", idStr, "-topic", "2", "-level", "B1"); !strings.Contains(out, "open for votes: Vetted ("+chID+")") {
		t.Fatalf("approve: %q", out)
	}
	if e := c.fails(1, "channel-vote", "approve", idStr, "-topic", "7"); !strings.Contains(e, "not an active topic") {
		t.Fatalf("retired topic: %q", e)
	}
	_, err = st.VoteChannel(ctx, store.VoteWeek(time.Now()), user, pending.ID, 3)
	testutil.Must(t, err)
	if out := c.ok("channel-vote", "board"); !strings.Contains(out, "1 votes") || !strings.Contains(out, "Vetted") {
		t.Fatalf("board: %q", out)
	}
	c.ok("channel-vote", "board", "-week", "2026-01-05")
	c.fails(1, "channel-vote", "board", "-week", "soon")

	// Winner of this week: dry run, then for real.
	week := time.Now().Format(time.DateOnly)
	if out := c.ok("channel-vote", "winner", "-week", week, "-dry-run"); !strings.Contains(out, "Vetted") {
		t.Fatalf("dry run: %q", out)
	}
	if out := c.ok("channel-vote", "winner", "-week", week); !strings.Contains(out, "added "+chID+" to the catalog") {
		t.Fatalf("winner: %q", out)
	}
	ch, err := st.GetChannel(ctx, chID)
	testutil.Must(t, err)
	if ch.UploadsPlaylistID != "UUvet" || ch.DefaultTopicID == nil || *ch.DefaultTopicID != 2 {
		t.Fatalf("winner channel %+v", ch)
	}
	if e := c.fails(1, "channel-vote", "winner", "-week", "2020-01-06"); !strings.Contains(e, "no open suggestion") {
		t.Fatalf("empty week: %q", e)
	}
	c.fails(1, "channel-vote", "winner", "-week", "soon")
	if e := c.fails(1, "channel-vote", "winner", "-id", idStr); !strings.Contains(e, "won") {
		t.Fatalf("winner twice: %q", e)
	}

	// Approving a channel already in the catalog is refused; reject instead.
	again, _, err := st.SuggestChannel(ctx, store.NewSuggestion{Ref: "h:@again", Input: "@vetted", Status: "pending_review", SuggestedBy: user})
	testutil.Must(t, err)
	if e := c.fails(1, "channel-vote", "approve", itoa(again.ID)); !strings.Contains(e, "already in the catalog") {
		t.Fatalf("approve catalog channel: %q", e)
	}
	if e := c.fails(1, "channel-vote", "reject", itoa(again.ID)); !strings.Contains(e, "-reason is required") {
		t.Fatalf("reject without reason: %q", e)
	}
	if out := c.ok("channel-vote", "reject", itoa(again.ID), "-reason", "already here"); !strings.Contains(out, "rejected") {
		t.Fatalf("reject: %q", out)
	}
	c.fails(1, "channel-vote", "reject", "x", "-reason", "r")
	c.fails(1, "channel-vote", "reject", "99999", "-reason", "r")
	c.fails(1, "channel-vote", "approve", "x")
	c.fails(1, "channel-vote", "approve", "99999")

	// A vetting failure is a warning only; a YouTube failure stops the approval.
	weak, _, err := st.SuggestChannel(ctx, store.NewSuggestion{Ref: "h:@weak", Input: "@weak", Status: "pending_review", SuggestedBy: user})
	testutil.Must(t, err)
	c.yt.Channels["@weak"] = testutil.YTChannel{ID: "UCweak0000000000000000aa", Handle: "@weak", Title: "Weak"}
	if out := c.ok("channel-vote", "approve", itoa(weak.ID)); !strings.Contains(out, "warning: vetting says") {
		t.Fatalf("weak approve: %q", out)
	}
	dup, _, err := st.SuggestChannel(ctx, store.NewSuggestion{Ref: "h:@weakdup", Input: "@weak", Status: "pending_review", SuggestedBy: user})
	testutil.Must(t, err)
	if e := c.fails(1, "channel-vote", "approve", itoa(dup.ID)); !strings.Contains(e, "already suggested") {
		t.Fatalf("duplicate approve: %q", e)
	}
	c.yt.Fail = map[string]int{"channels": 500}
	c.fails(1, "channel-vote", "approve", itoa(dup.ID))
	// The winner's channel cannot be resolved on YouTube.
	_, err = st.VoteChannel(ctx, store.VoteWeek(time.Now()), user, weak.ID, 3)
	testutil.Must(t, err)
	c.fails(1, "channel-vote", "winner", "-id", itoa(weak.ID))
	c.yt.Fail = nil

	// Without a YouTube key the admin passes the channel id and title.
	c.noYouTube = true
	manual, _, err := st.SuggestChannel(ctx, store.NewSuggestion{Ref: "h:@manual", Input: "@manual", Status: "pending_review", SuggestedBy: user})
	testutil.Must(t, err)
	if e := c.fails(1, "channel-vote", "approve", itoa(manual.ID)); !strings.Contains(e, "pass -channel") {
		t.Fatalf("no key, no channel: %q", e)
	}
	if e := c.fails(1, "channel-vote", "approve", itoa(manual.ID), "-channel", "UCmanual00000000000000aa"); !strings.Contains(e, "pass -title") {
		t.Fatalf("no key, no title: %q", e)
	}
	c.ok("channel-vote", "approve", itoa(manual.ID), "-channel", "UCmanual00000000000000aa", "-title", "Manual")
	_, err = st.VoteChannel(ctx, store.VoteWeek(time.Now()), user, manual.ID, 3)
	testutil.Must(t, err)
	if out := c.ok("channel-vote", "winner", "-id", itoa(manual.ID)); !strings.Contains(out, "added UCmanual00000000000000aa") {
		t.Fatalf("manual winner: %q", out)
	}
	// A suggestion without a channel id cannot win.
	if e := c.fails(1, "channel-vote", "winner", "-id", itoa(dup.ID)); !strings.Contains(e, "has no channel id") {
		t.Fatalf("no channel id: %q", e)
	}

	// Database failures.
	c.exec(`DROP TABLE channel_vote_tallies CASCADE`)
	c.fails(1, "channel-vote", "board")
	c.fails(1, "channel-vote", "winner")
	c.exec(`DROP TABLE channel_suggestions CASCADE`)
	c.fails(1, "channel-vote", "pending")
}

func itoa(n int64) string {
	b, _ := json.Marshal(n)
	return string(b)
}

func TestExportStaticWriteFailures(t *testing.T) {
	c := newCLI(t)
	testutil.SeedCatalog(t, c.env.Store)
	// Each output file is blocked by a directory of the same name.
	for _, f := range []string{"catalog.json", "subs/vid00000001.vi.json", "clips.json", "dict.vi.json"} {
		dir := t.TempDir()
		testutil.Must(t, os.MkdirAll(filepath.Join(dir, f), 0o755))
		c.fails(1, "export-static", "-out", dir)
	}
}

func TestClipsAllReportsFailures(t *testing.T) {
	c := newCLI(t)
	testutil.SeedCatalog(t, c.env.Store)
	c.exec(`UPDATE subtitle_tracks SET cues = '[{"i":"x"}]' WHERE video_id = 'vid00000002' AND lang = 'en'`)
	code, out, errOut := c.run("clips", "all")
	if code != 0 || !strings.Contains(out, "clips picked for 2 videos (1 failed)") || !strings.Contains(errOut, "vid00000002:") {
		t.Fatalf("clips all: %d %q %q", code, out, errOut)
	}
	c.exec(`DROP TABLE videos CASCADE`)
	c.fails(1, "clips", "all")
}

func TestExplainStaticWriteFailure(t *testing.T) {
	c := newCLI(t)
	testutil.SeedCatalog(t, c.env.Store)
	dir := t.TempDir()
	c.ok("export-static", "-out", dir)
	gem := testutil.Gemini(t, testutil.Answer)
	t.Setenv("GEMINI_BASE_URL", gem.URL)
	blocker := writeFile(t, "out", "x") // -out is a file: answers cannot be written
	if e := c.fails(1, "explain-static", "-subs", filepath.Join(dir, "subs"), "-out", blocker, "-video", "vid00000001"); !strings.Contains(e, "vid00000001") {
		t.Fatalf("write failure: %q", e)
	}
}

func TestApproveAndWinnerEdgeCases(t *testing.T) {
	c := newCLI(t)
	ctx := context.Background()
	st := c.env.Store
	user := uuid.New()
	c.exec(`INSERT INTO users (id, firebase_uid) VALUES ($1, 'voter')`, user)
	// A suggestion that already has a channel id is vetted by that id.
	const chID = "UCknown0000000000000000a"
	known := chID
	s, _, err := st.SuggestChannel(ctx, store.NewSuggestion{Ref: "id:" + chID, Input: "https://youtube.com/channel/" + chID, ChannelID: &known, Status: "pending_review", SuggestedBy: user})
	testutil.Must(t, err)
	c.yt.Channels[chID] = testutil.YTChannel{ID: chID, Handle: "@known", Title: "Known"}
	c.ok("channel-vote", "approve", itoa(s.ID), "-title", "Given title")
	got, _ := st.GetChannelSuggestion(ctx, s.ID)
	if got.Title != "Given title" || got.Status != "open" {
		t.Fatalf("approved %+v", got)
	}
	_, err = st.VoteChannel(ctx, store.VoteWeek(time.Now()), user, s.ID, 3)
	testutil.Must(t, err)
	// The winner's channel cannot be stored.
	c.exec(`ALTER TABLE channels ADD CONSTRAINT no_more CHECK (id <> '` + chID + `') NOT VALID`)
	c.fails(1, "channel-vote", "winner", "-id", itoa(s.ID))
	// The catalog check fails.
	c.exec(`ALTER TABLE channels RENAME TO channels_gone`)
	c.fails(1, "channel-vote", "approve", itoa(s.ID))
	c.exec(`ALTER TABLE channels_gone RENAME TO channels`)
	// Approval itself fails.
	c.exec(`ALTER TABLE channel_suggestions ADD CONSTRAINT no_open CHECK (status <> 'open' OR id <> ` + itoa(s.ID) + `) NOT VALID`)
	c.exec(`UPDATE channel_suggestions SET status = 'pending_review' WHERE id = $1`, s.ID)
	c.fails(1, "channel-vote", "approve", itoa(s.ID))
	c.exec(`ALTER TABLE channel_suggestions DROP CONSTRAINT no_open`)
	c.exec(`ALTER TABLE channel_suggestions ADD CONSTRAINT no_reject CHECK (status <> 'rejected') NOT VALID`)
	c.fails(1, "channel-vote", "reject", itoa(s.ID), "-reason", "x")
}
