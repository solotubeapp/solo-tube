// Command stctl is the operator CLI: migrations, channel seeding, crawling, manual
// transcript import and synchronous processing (useful before the worker fleet runs).
//
//	stctl migrate
//	stctl import-channels -csv channels.csv -top 20
//	stctl crawl [-backfill] <channel_id>|all
//	stctl add-video <video_id>
//	stctl import-transcript <video_id> <groq_verbose.json>
//	stctl process <video_id>
//	stctl status
//	stctl import-batch [-dict] [-force] DATA_DIR   load results of `batch run` (home pipeline)
package main

import (
	"context"
	"encoding/csv"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/app"
	"github.com/solotubeapp/solo-tube/backend/internal/batch"
	"github.com/solotubeapp/solo-tube/backend/internal/dict"
	"github.com/solotubeapp/solo-tube/backend/internal/pipeline"
	"github.com/solotubeapp/solo-tube/backend/internal/segment"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/stt"
	"github.com/solotubeapp/solo-tube/backend/internal/youtube"
)

func main() {
	if len(os.Args) < 2 {
		usage()
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	d, err := app.Open(ctx, "stctl", os.Args[1] == "migrate")
	if err != nil {
		fail(err)
	}
	defer d.Close()
	args := os.Args[2:]
	switch os.Args[1] {
	case "migrate":
		fmt.Println("migrations applied")
	case "import-channels":
		err = importChannels(ctx, d, args)
	case "crawl":
		err = crawl(ctx, d, args)
	case "add-video":
		err = addVideo(ctx, d, args)
	case "import-transcript":
		err = importTranscript(ctx, d, args)
	case "process":
		if len(args) != 1 {
			usage()
		}
		err = d.Pipeline.ProcessVideo(ctx, args[0])
	case "status":
		err = status(ctx, d)
	case "export-static":
		err = exportStatic(ctx, d, args)
	case "import-batch":
		err = importBatch(ctx, d, args)
	default:
		usage()
	}
	if err != nil {
		fail(err)
	}
}

func usage() {
	fmt.Fprintln(os.Stderr, "usage: stctl migrate | import-channels -csv FILE -top N | crawl [-backfill] ID|all | add-video ID | import-transcript ID FILE | process ID | status | export-static -out DIR | import-batch [-dict] [-force] DATA_DIR")
	os.Exit(2)
}

func fail(err error) {
	fmt.Fprintln(os.Stderr, "error:", err)
	os.Exit(1)
}

// topicIDs maps the research sheet's topic names to topic ids (prefix match, so
// "Entertain (MrBeast-style)" maps to Entertainment).
var topicIDs = []struct {
	prefix string
	id     int16
}{
	{"business", 1}, {"tech", 2}, {"science", 3}, {"daily", 4}, {"travel", 5},
	{"food", 6}, {"tv", 7}, {"movie", 8}, {"history", 9}, {"entertain", 10},
}

func topicID(name string) (int16, bool) {
	n := strings.ToLower(strings.TrimSpace(name))
	for _, t := range topicIDs {
		if strings.HasPrefix(n, t.prefix) {
			return t.id, true
		}
	}
	return 0, false
}

func importChannels(ctx context.Context, d *app.Deps, args []string) error {
	fs := flag.NewFlagSet("import-channels", flag.ExitOnError)
	path := fs.String("csv", "", "channel sheet (topic,rank,channel,handle,...,channel_id)")
	top := fs.Int("top", 20, "channels per topic (by rank)")
	_ = fs.Parse(args)
	f, err := os.Open(*path)
	if err != nil {
		return err
	}
	defer f.Close()
	r := csv.NewReader(f)
	head, err := r.Read()
	if err != nil {
		return err
	}
	col := map[string]int{}
	for i, h := range head {
		col[strings.TrimSpace(h)] = i
	}
	for _, need := range []string{"topic", "rank", "channel", "handle", "channel_id"} {
		if _, ok := col[need]; !ok {
			return fmt.Errorf("csv is missing column %q", need)
		}
	}
	n := 0
	for {
		rec, err := r.Read()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return err
		}
		rank, _ := strconv.Atoi(rec[col["rank"]])
		if rank < 1 || rank > *top {
			continue
		}
		tid, ok := topicID(rec[col["topic"]])
		if !ok {
			return fmt.Errorf("unknown topic %q", rec[col["topic"]])
		}
		id := strings.TrimSpace(rec[col["channel_id"]])
		if !strings.HasPrefix(id, "UC") {
			return fmt.Errorf("row %q has no channel id", rec[col["channel"]])
		}
		var handle *string
		if h := strings.TrimSpace(rec[col["handle"]]); h != "" {
			handle = &h
		}
		if err := d.Store.UpsertChannel(ctx, store.Channel{ID: id, Handle: handle, Title: rec[col["channel"]], DefaultTopicID: &tid}); err != nil {
			return fmt.Errorf("channel %s: %w", id, err)
		}
		n++
	}
	fmt.Printf("imported %d channels (top %d per topic); run `stctl crawl all` to fetch their videos\n", n, *top)
	return nil
}

func crawl(ctx context.Context, d *app.Deps, args []string) error {
	fs := flag.NewFlagSet("crawl", flag.ExitOnError)
	backfill := fs.Bool("backfill", false, "also queue the channel's best older videos")
	_ = fs.Parse(args)
	if fs.NArg() != 1 {
		usage()
	}
	ids := []string{fs.Arg(0)}
	if fs.Arg(0) == "all" {
		var err error
		if ids, err = d.Store.ActiveChannelIDs(ctx); err != nil {
			return err
		}
	}
	var errs []error
	for _, id := range ids {
		if err := d.Pipeline.CrawlChannel(ctx, id, *backfill); err != nil {
			errs = append(errs, fmt.Errorf("%s: %w", id, err))
			fmt.Fprintln(os.Stderr, "crawl failed:", id, err)
		}
	}
	return errors.Join(errs...)
}

// addVideo registers one video (and its channel) and queues it for the edge agent.
func addVideo(ctx context.Context, d *app.Deps, args []string) error {
	if len(args) != 1 {
		usage()
	}
	vids, err := d.Pipeline.YT.Videos(ctx, args)
	if err != nil {
		return err
	}
	if len(vids) == 0 {
		return fmt.Errorf("video %s not found on YouTube", args[0])
	}
	v := vids[0]
	exists, err := d.Store.ChannelExists(ctx, v.ChannelID)
	if err != nil {
		return err
	}
	if !exists {
		ch, err := d.Pipeline.YT.ResolveChannel(ctx, v.ChannelID)
		if err != nil {
			return err
		}
		var handle *string
		if ch.Handle != "" {
			handle = &ch.Handle
		}
		if err := d.Store.UpsertChannel(ctx, store.Channel{ID: ch.ID, Handle: handle, Title: ch.Title, Description: ch.Description,
			ThumbnailURL: ch.ThumbnailURL, UploadsPlaylistID: ch.UploadsPlaylist, SubscriberCount: ch.Subscribers, VideoCount: ch.Videos}); err != nil {
			return err
		}
	}
	ok, reason := youtube.Eligibility(v, time.Hour)
	status := "discovered"
	if !ok {
		status = "rejected"
	}
	if _, err := d.Store.UpsertVideoMeta(ctx, store.VideoMeta{ID: v.ID, ChannelID: v.ChannelID, Title: v.Title, Description: v.Description,
		ThumbnailURL: v.ThumbnailURL, PublishedAt: v.PublishedAt, DurationSec: int(v.Duration.Seconds()), ViewCount: v.Views, LikeCount: v.Likes},
		status, reason); err != nil {
		return err
	}
	if !ok {
		return fmt.Errorf("video %s is not eligible: %s", v.ID, reason)
	}
	if err := d.Store.QueueVideo(ctx, v.ID, 50); err != nil {
		return err
	}
	fmt.Printf("queued %s (%s)\n", v.ID, v.Title)
	return nil
}

// importTranscript loads a Groq verbose_json file produced outside the edge agent.
func importTranscript(ctx context.Context, d *app.Deps, args []string) error {
	if len(args) != 2 {
		usage()
	}
	raw, err := os.ReadFile(args[1])
	if err != nil {
		return err
	}
	var v stt.GroqVerbose
	if err := json.Unmarshal(raw, &v); err != nil {
		return fmt.Errorf("parse %s: %w", args[1], err)
	}
	t := stt.FromGroq(v, 0)
	if len(t.Words) == 0 {
		return errors.New("transcript has no word timestamps")
	}
	if err := d.Store.SaveTranscript(ctx, args[0], "", "stt", t.Model, "en", t.Words, t.Segments); err != nil {
		if errors.Is(err, store.ErrNotFound) {
			return fmt.Errorf("video %s is not in the catalog; run `stctl add-video %s` first", args[0], args[0])
		}
		return err
	}
	fmt.Printf("imported transcript for %s (%d words); run `stctl process %s` or let the worker pick it up\n", args[0], len(t.Words), args[0])
	return nil
}

func status(ctx context.Context, d *app.Deps) error {
	rows, err := d.Store.VideoStatusCounts(ctx)
	if err != nil {
		return err
	}
	for _, r := range rows {
		fmt.Printf("%-14s %d\n", r.Status, r.Count)
	}
	return nil
}

// exportStatic writes a read-only snapshot (catalog, merged subtitles, dictionary) for
// the web preview, which runs without a backend.
func exportStatic(ctx context.Context, d *app.Deps, args []string) error {
	fs := flag.NewFlagSet("export-static", flag.ExitOnError)
	out := fs.String("out", "", "output directory")
	lang := fs.String("lang", "vi", "native language")
	_ = fs.Parse(args)
	if *out == "" {
		usage()
	}
	if err := os.MkdirAll(filepath.Join(*out, "subs"), 0o755); err != nil {
		return err
	}
	vids, err := d.Store.ExportReadyVideos(ctx)
	if err != nil {
		return err
	}
	if err := writeJSON(filepath.Join(*out, "catalog.json"), map[string]any{"videos": vids, "exported_at": time.Now().UTC()}); err != nil {
		return err
	}
	type cueOut struct {
		ID    int     `json:"i"`
		Start float64 `json:"s"`
		End   float64 `json:"e"`
		EN    string  `json:"en"`
		TR    string  `json:"tr"`
	}
	for _, v := range vids {
		en, err := d.Store.GetTrack(ctx, v.ID, "en")
		if err != nil {
			return fmt.Errorf("%s en track: %w", v.ID, err)
		}
		var cues []segment.Cue
		if err := json.Unmarshal(en.Cues, &cues); err != nil {
			return err
		}
		tr := map[int]string{}
		if t, err := d.Store.GetTrack(ctx, v.ID, *lang); err == nil {
			var lines []struct {
				ID   int    `json:"i"`
				Text string `json:"t"`
			}
			if err := json.Unmarshal(t.Cues, &lines); err != nil {
				return err
			}
			for _, l := range lines {
				tr[l.ID] = l.Text
			}
		}
		outCues := make([]cueOut, len(cues))
		for i, c := range cues {
			outCues[i] = cueOut{c.ID, c.Start, c.End, c.Text, tr[c.ID]}
		}
		if err := writeJSON(filepath.Join(*out, "subs", v.ID+"."+*lang+".json"), map[string]any{"video_id": v.ID, "lang": *lang, "cues": outCues}); err != nil {
			return err
		}
	}
	entries, forms, err := d.Store.DictionaryDump(ctx, *lang)
	if err != nil {
		return err
	}
	if err := writeJSON(filepath.Join(*out, "dict."+*lang+".json"), map[string]any{"entries": entries, "forms": forms}); err != nil {
		return err
	}
	fmt.Printf("exported %d videos, %d dictionary entries to %s\n", len(vids), len(entries), *out)
	return nil
}

func writeJSON(path string, v any) error {
	b, err := json.Marshal(v)
	if err != nil {
		return err
	}
	return os.WriteFile(path, b, 0o644)
}

// importBatch loads the results of the home pipeline (cmd/batch) into the database:
// channel, video, transcript, both subtitle tracks and the analysis, in the status the
// batch QA gate gave them. A video that is already ready is left alone unless -force.
// With -dict the dictionary is prefilled for the imported videos' words (Gemini).
func importBatch(ctx context.Context, d *app.Deps, args []string) error {
	fs := flag.NewFlagSet("import-batch", flag.ExitOnError)
	withDict := fs.Bool("dict", false, "prefill the dictionary for the imported videos")
	force := fs.Bool("force", false, "replace videos that are already ready")
	_ = fs.Parse(args)
	if fs.NArg() != 1 {
		usage()
	}
	p := batch.Paths{Root: fs.Arg(0)}
	files, err := filepath.Glob(filepath.Join(p.Root, "videos", "*", "result.json"))
	if err != nil {
		return err
	}
	var imported, kept int
	var texts []string
	for _, f := range files {
		var r batch.Result
		raw, err := os.ReadFile(f)
		if err != nil {
			return err
		}
		if err := json.Unmarshal(raw, &r); err != nil {
			return fmt.Errorf("%s: %w", f, err)
		}
		ok, err := importOne(ctx, d, p, r, *force)
		if err != nil {
			return fmt.Errorf("%s: %w", r.Video.ID, err)
		}
		if !ok {
			kept++
			continue
		}
		imported++
		for _, c := range r.EN.Cues {
			texts = append(texts, c.Text)
		}
	}
	fmt.Printf("imported %d videos, skipped %d (already ready, hidden or being processed)\n", imported, kept)
	if *withDict && len(texts) > 0 {
		missing, err := d.Store.MissingForms(ctx, dict.FormsInText(texts), pipeline.NativeLangs)
		if err != nil {
			return err
		}
		if len(missing) > 0 {
			if err := d.Dict.Generate(ctx, missing, pipeline.NativeLangs); err != nil {
				return fmt.Errorf("dictionary prefill: %w", err)
			}
		}
		fmt.Printf("dictionary: %d new words\n", len(missing))
	}
	return nil
}

func importOne(ctx context.Context, d *app.Deps, p batch.Paths, r batch.Result, force bool) (bool, error) {
	v := r.Video
	if v.ID == "" || v.ChannelID == "" {
		return false, errors.New("result has no video or channel id")
	}
	var tr stt.Transcript
	raw, err := os.ReadFile(p.Transcript(v.ID))
	if err != nil {
		return false, err
	}
	if err := json.Unmarshal(raw, &tr); err != nil {
		return false, err
	}
	exists, err := d.Store.ChannelExists(ctx, v.ChannelID)
	if err != nil {
		return false, err
	}
	if !exists {
		tid := v.TopicID
		if err := d.Store.UpsertChannel(ctx, store.Channel{ID: v.ChannelID, Title: v.Channel, ThumbnailURL: v.ChannelThumb,
			SubscriberCount: v.ChannelSubs, DefaultTopicID: &tid}); err != nil {
			return false, err
		}
	}
	inserted, err := d.Store.UpsertVideoMeta(ctx, store.VideoMeta{ID: v.ID, ChannelID: v.ChannelID, Title: v.Title,
		Description: v.Description, ThumbnailURL: v.Thumbnail, PublishedAt: v.PublishedAt, DurationSec: v.DurationSec,
		ViewCount: v.Views, LikeCount: v.Likes}, "discovered", "")
	if err != nil {
		return false, err
	}
	if !inserted {
		cur, err := d.Store.VideoStatus(ctx, v.ID)
		if err != nil {
			return false, err
		}
		if cur == "hidden" || cur == "rejected" {
			return false, nil // an operator decision; never overridden by an import
		}
		// The lease keeps the cloud worker away while the batch result is written.
		claimed, wasReady, err := d.Store.ClaimForProcessing(ctx, v.ID, 5*time.Minute)
		if err != nil {
			return false, err
		}
		if wasReady && !force {
			_ = d.Store.ReleaseProcessLease(ctx, v.ID)
			return false, nil
		}
		if !claimed && cur != "discovered" && cur != "queued_audio" && cur != "fetching_audio" {
			return false, nil // another run is processing it right now
		}
	}
	trackStatus := "published"
	if r.Status != "ready" {
		trackStatus = "needs_review"
	}
	enCues, _ := json.Marshal(r.EN.Cues)
	enIssues, _ := json.Marshal(r.EN.QA.Issues)
	viLines, _ := json.Marshal(r.VI.Lines)
	viIssues, _ := json.Marshal(r.VI.QA.Issues)
	enScore, viScore := float32(r.EN.QA.Score), float32(r.VI.QA.Score)
	tracks := []store.Track{
		{VideoID: v.ID, Lang: "en", Kind: "original", Source: "stt", ModelVersion: r.EN.ModelVersion, Cues: enCues,
			CueCount: len(r.EN.Cues), QAScore: &enScore, QAIssues: enIssues, Status: trackStatus},
		{VideoID: v.ID, Lang: pipeline.NativeLangs, Kind: "translation", Source: "llm", ModelVersion: r.VI.ModelVersion,
			Cues: viLines, CueCount: len(r.VI.Lines), QAScore: &viScore, QAIssues: viIssues, Status: trackStatus},
	}
	a := store.VideoAnalysis{Level: r.Analysis.Level, CEFR: r.Analysis.CEFR, WPM: r.Analysis.WPM, Features: r.Analysis.Features,
		Topics: r.Analysis.Topics, Tags: r.Analysis.Tags, Embedding: r.Analysis.Embedding}
	if a.Features == nil {
		a.Features = map[string]any{}
	}
	a.Features["source"] = "batch"
	if err := d.Store.ImportProcessed(ctx, v.ID, tr.Model, tr.Words, tr.Segments, tracks, a, r.Status, r.Reason); err != nil {
		_ = d.Store.ReleaseProcessLease(context.WithoutCancel(ctx), v.ID)
		return false, err
	}
	return true, nil
}
