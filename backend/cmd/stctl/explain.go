package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/app"
	"github.com/solotubeapp/solo-tube/backend/internal/explain"
	"github.com/solotubeapp/solo-tube/backend/internal/llm"
)

// AI explain pre-generation (wave 2).

func logf(format string, args ...any) {
	fmt.Fprintf(stderr, time.Now().Format("15:04:05")+" "+format+"\n", args...)
}

func printStats(label string, st explain.BatchStats) {
	fmt.Fprintf(stdout, "%s: %d explainable lines, %d already done, %d generated, %d failed; tokens in %d, out %d, thinking %d\n",
		label, st.Lines, st.Cached, st.Generated, st.Failed, st.Usage.Prompt, st.Usage.Output, st.Usage.Thoughts)
}

// quotaStop is the error a batch run ends with when the model's quota is exhausted.
func quotaStop(err error) error {
	return fmt.Errorf("stopped early: %w\n"+
		"Answers made so far are saved; run the same command again to continue where it stopped once the quota "+
		"resets (Gemini's per-day limits reset at midnight Pacific time) or with a key on a higher tier", err)
}

// explainBatch fills the shared answer cache for every line of one or all ready
// videos. Lines that already have a current answer are skipped, so it can be stopped
// (Ctrl-C) and run again.
func explainBatch(ctx context.Context, d *app.Deps, args []string) error {
	fs := newFlagSet("explain-batch")
	video := fs.String("video", "", "video id")
	all := fs.Bool("all", false, "every ready video")
	lang := fs.String("lang", "vi", "learner language")
	batch := fs.Int("batch", 6, "lines per LLM call")
	conc := fs.Int("concurrency", 4, "LLM calls in flight")
	force := fs.Bool("force", false, "regenerate lines that already have an answer")
	if err := fs.Parse(args); err != nil {
		return errUsage
	}
	if (*video == "") == !*all {
		return errUsage
	}
	if d.Cfg.GeminiAPIKey == "" {
		return errors.New("GEMINI_API_KEY is not set")
	}
	ids := []string{*video}
	if *all {
		var err error
		if ids, err = d.Store.VideoIDsByStatus(ctx, "ready", 100_000); err != nil {
			return err
		}
	}
	// Batched calls return several answers: give them more time than a live request.
	svc := &explain.Service{Store: d.Store, Explainer: &explain.Explainer{LLM: d.LLM, Model: d.Cfg.ExplainModel, Timeout: 2 * time.Minute, MaxAttempts: 3}}
	var total explain.BatchStats
	var errs []error
	for i, id := range ids {
		st, err := svc.BatchVideo(ctx, id, explain.BatchOptions{Lang: *lang, BatchSize: *batch, Concurrency: *conc, Force: *force, Logf: logf})
		total.Add(st)
		printStats(fmt.Sprintf("[%d/%d] %s", i+1, len(ids), id), st)
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if errors.Is(err, llm.ErrQuotaExhausted) {
			printStats(fmt.Sprintf("total so far (%d of %d videos)", i+1, len(ids)), total)
			return quotaStop(err)
		}
		if err != nil {
			logf("%s: %v", id, err)
			errs = append(errs, fmt.Errorf("%s: %w", id, err))
		}
	}
	printStats(fmt.Sprintf("total (%d videos, model %s, prompt %s)", len(ids), d.Cfg.ExplainModel, explain.PromptVersion), total)
	return errors.Join(errs...)
}

// exportExplain writes data/explain/<id>.<lang>.json for the static preview from the
// shared cache. Videos without answers get no file. Returns the number of answers.
func exportExplain(ctx context.Context, d *app.Deps, videoID, lang, dir string) (int, error) {
	rows, err := d.Store.ExplainCacheForVideo(ctx, videoID, lang, explain.PromptVersion)
	if err != nil || len(rows) == 0 {
		return 0, err
	}
	in, err := (&explain.Service{Store: d.Store}).LoadVideo(ctx, videoID, lang)
	if err != nil {
		return 0, err
	}
	f, err := explain.StaticFromCache(videoID, lang, in.Lines, rows)
	if err != nil {
		return 0, err
	}
	return len(f.Items), explain.WriteStatic(explain.StaticPath(dir, videoID, lang), f)
}

// explainStatic generates the static preview's answers straight from snapshot
// subtitle files (data/subs/<id>.<lang>.json), with the same prompt and LLM code as
// the server, and no database. Resumable: existing answers in -out are kept.
func explainStatic(ctx context.Context, args []string) error {
	fs := newFlagSet("explain-static")
	subs := fs.String("subs", "", "snapshot subtitles directory (data/subs)")
	out := fs.String("out", "", "output directory (data/explain)")
	catalog := fs.String("catalog", "", "snapshot catalog.json for video titles (default: <subs>/../catalog.json)")
	lang := fs.String("lang", "vi", "learner language")
	video := fs.String("video", "", "only this video id")
	batch := fs.Int("batch", 6, "lines per LLM call")
	conc := fs.Int("concurrency", 4, "LLM calls in flight")
	force := fs.Bool("force", false, "regenerate lines that already have an answer")
	if err := fs.Parse(args); err != nil {
		return errUsage
	}
	if *subs == "" || *out == "" {
		return errUsage
	}
	key := os.Getenv("GEMINI_API_KEY")
	if key == "" {
		return errors.New("GEMINI_API_KEY is not set")
	}
	model := os.Getenv("EXPLAIN_MODEL")
	if model == "" {
		model = "gemini-3.1-flash-lite"
	}
	gem := llm.NewGemini(key)
	if base := os.Getenv("GEMINI_BASE_URL"); base != "" {
		gem.BaseURL = base // test servers
	}
	if *catalog == "" {
		*catalog = filepath.Join(filepath.Dir(filepath.Clean(*subs)), "catalog.json")
	}
	titles, err := explain.CatalogTitles(*catalog)
	if err != nil {
		logf("no titles (%v); explaining without video titles", err)
		titles = map[string][2]string{}
	}
	files, err := explain.SubsFiles(*subs, *lang)
	if err != nil {
		return err
	}
	e := &explain.Explainer{LLM: gem, Model: model, Timeout: 2 * time.Minute, MaxAttempts: 3}
	var total explain.BatchStats
	var errs []error
	n := 0
	for _, path := range files {
		if *video != "" && !strings.HasPrefix(filepath.Base(path), *video+".") {
			continue
		}
		n++
		in, err := explain.LoadSubsInput(path, titles)
		if err != nil {
			errs = append(errs, err)
			continue
		}
		st, err := e.GenerateStatic(ctx, in, explain.StaticPath(*out, in.VideoID, *lang),
			explain.BatchOptions{Lang: *lang, BatchSize: *batch, Concurrency: *conc, Force: *force, Logf: logf})
		total.Add(st)
		printStats(in.VideoID, st)
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if errors.Is(err, llm.ErrQuotaExhausted) {
			printStats(fmt.Sprintf("total so far (%d videos)", n), total)
			return quotaStop(err)
		}
		if err != nil {
			errs = append(errs, fmt.Errorf("%s: %w", in.VideoID, err))
		}
	}
	printStats(fmt.Sprintf("total (%d videos, model %s, prompt %s) -> %s", n, model, explain.PromptVersion, *out), total)
	return errors.Join(errs...)
}
