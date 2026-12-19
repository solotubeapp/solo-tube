// Command stctl is the operator CLI: migrations, channel seeding, crawling, manual
// transcript import and synchronous processing (useful before the worker fleet runs).
//
//	stctl migrate
//	stctl maintenance          (partition indexes, search backfill: resumable, runs to the end)
//	stctl import-channels -csv channels.csv [-top 10]   (TV rows are skipped: topic retired)
//	stctl crawl [-backfill] <channel_id>|all
//	stctl add-video <video_id>
//	stctl import-transcript <video_id> <groq_verbose.json>
//	stctl process <video_id>
//	stctl status
//	stctl clips <video_id>|all
//	stctl export-static -out DIR [-lang vi]
//	stctl import-pronunciation -tips FILE [-manifest FILE -base-url URL] [-lang vi] [-dry-run]
//	stctl explain-batch -video ID | -all [-lang vi] [-batch 6] [-concurrency 4] [-force]
//	stctl explain-static -subs DIR -out DIR [-catalog FILE] [-lang vi]   (no database needed)
//	stctl theme status|off|on|effects on|off|force PACK|auto|playlist PACK ...  (seasonal.go)
//	stctl theme export-static -out FILE                                      (no database needed)
//	stctl channel-vote board|pending|approve ID|reject ID|winner              (seasonal.go)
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
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/app"
	"github.com/solotubeapp/solo-tube/backend/internal/pron"
	"github.com/solotubeapp/solo-tube/backend/internal/segment"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/stt"
	"github.com/solotubeapp/solo-tube/backend/internal/youtube"
)

// exit is os.Exit; tests replace it.
var exit = os.Exit

func main() { exit(start(context.Background(), os.Args[1:])) }

// start runs one command, cancelled on SIGINT/SIGTERM, and returns its exit code.
func start(parent context.Context, args []string) int {
	ctx, stop := signal.NotifyContext(parent, os.Interrupt, syscall.SIGTERM)
	defer stop()
	return run(ctx, args)
}

// Where commands write (tests capture them) and how they reach the database (tests
// swap in fakes for the external services).
var (
	stdout   io.Writer = os.Stdout
	stderr   io.Writer = os.Stderr
	openDeps           = app.Open
	clock              = time.Now // "now" for date-dependent output
)

// errUsage makes run print the usage line and exit with status 2.
var errUsage = errors.New("usage")

const usageText = "usage: stctl migrate | maintenance | import-channels -csv FILE [-top 10] | crawl [-backfill] ID|all | add-video ID | import-transcript ID FILE | process ID | status | clips ID|all | export-static -out DIR | import-pronunciation -tips FILE [-manifest FILE -base-url URL] | explain-batch -video ID|-all [-lang vi] | explain-static -subs DIR -out DIR [-lang vi] | theme status|off|on|effects on|off|force PACK [-for D]|auto|playlist PACK list|add|remove|clear|export-static -out FILE | channel-vote board|pending|approve ID|reject ID -reason R|winner [-week D] [-id N]"

// run executes one command and returns the process exit status: 0 on success, 1 on
// an error, 2 on a usage error.
func run(ctx context.Context, args []string) int {
	err := dispatch(ctx, args)
	switch {
	case errors.Is(err, errUsage):
		fmt.Fprintln(stderr, usageText)
		return 2
	case err != nil:
		fmt.Fprintln(stderr, "error:", err)
		return 1
	}
	return 0
}

// newFlagSet returns a command's flag set; a parse error is reported to stderr and
// returned instead of exiting the process.
func newFlagSet(name string) *flag.FlagSet {
	fs := flag.NewFlagSet(name, flag.ContinueOnError)
	fs.SetOutput(stderr)
	return fs
}

func dispatch(ctx context.Context, argv []string) error {
	if len(argv) < 1 {
		return errUsage
	}
	cmd, args := argv[0], argv[1:]
	if cmd == "explain-static" {
		// Works from snapshot files alone: no database or Redis.
		return explainStatic(ctx, args)
	}
	if cmd == "theme" && len(args) > 0 && args[0] == "export-static" {
		return themeExportStatic(args[1:])
	}
	d, err := openDeps(ctx, "stctl", cmd == "migrate")
	if err != nil {
		return err
	}
	defer d.Close()
	switch cmd {
	case "migrate":
		fmt.Fprintln(stdout, "migrations applied")
	case "maintenance":
		if err = d.Pipeline.RunMaintenance(ctx, 0); err == nil {
			fmt.Fprintln(stdout, "maintenance done")
		}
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
			return errUsage
		}
		err = d.Pipeline.ProcessVideo(ctx, args[0])
	case "status":
		err = status(ctx, d)
	case "clips":
		err = clips(ctx, d, args)
	case "export-static":
		err = exportStatic(ctx, d, args)
	case "import-pronunciation":
		err = importPronunciation(ctx, d, args)
	case "explain-batch":
		err = explainBatch(ctx, d, args)
	case "theme": // wave 3
		err = themeCmd(ctx, d, args)
	case "channel-vote": // wave 3
		err = channelVoteCmd(ctx, d, args)
	default:
		return errUsage
	}
	return err
}

// topicIDs maps the research sheet's topic names to topic ids (prefix match, so
// "Entertain (MrBeast-style)" maps to Entertainment).
var topicIDs = []struct {
	prefix string
	id     int16
}{
	{"business", 1}, {"tech", 2}, {"science", 3}, {"daily", 4}, {"travel", 5},
	{"food", 6}, {"movie", 8}, {"history", 9}, {"entertain", 10},
}

// skippedSheetTopics are research-sheet topics that are not imported: "TV" (topic 7,
// TV Shows) was retired by migration 00016.
var skippedSheetTopics = []string{"tv"}

// defaultChannelsPerTopic is how many channels of each topic are seeded (by rank).
// The owner raises it when more channels are wanted.
const defaultChannelsPerTopic = 10

// topicID maps a sheet topic name to its topic id. skip is true for a retired topic,
// ok is false for a name that matches no topic.
func topicID(name string) (id int16, skip, ok bool) {
	n := strings.ToLower(strings.TrimSpace(name))
	for _, p := range skippedSheetTopics {
		if strings.HasPrefix(n, p) {
			return 0, true, true
		}
	}
	for _, t := range topicIDs {
		if strings.HasPrefix(n, t.prefix) {
			return t.id, false, true
		}
	}
	return 0, false, false
}

// readChannelSheet reads the research sheet (topic,rank,channel,handle,...,channel_id)
// and returns the channels ranked 1..top of each imported topic, in sheet order, and
// how many of those ranks belonged to a skipped (retired) topic.
func readChannelSheet(src io.Reader, top int) (chans []store.Channel, skipped int, err error) {
	if top < 1 {
		return nil, 0, fmt.Errorf("-top must be at least 1, got %d", top)
	}
	r := csv.NewReader(src)
	head, err := r.Read()
	if err != nil {
		return nil, 0, err
	}
	col := map[string]int{}
	for i, h := range head {
		col[strings.TrimSpace(h)] = i
	}
	for _, need := range []string{"topic", "rank", "channel", "handle", "channel_id"} {
		if _, ok := col[need]; !ok {
			return nil, 0, fmt.Errorf("csv is missing column %q", need)
		}
	}
	for {
		rec, err := r.Read()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return nil, 0, err
		}
		rank, _ := strconv.Atoi(strings.TrimSpace(rec[col["rank"]]))
		if rank < 1 || rank > top {
			continue
		}
		tid, skip, ok := topicID(rec[col["topic"]])
		if !ok {
			return nil, 0, fmt.Errorf("unknown topic %q", rec[col["topic"]])
		}
		if skip {
			skipped++
			continue
		}
		id := strings.TrimSpace(rec[col["channel_id"]])
		if !strings.HasPrefix(id, "UC") {
			return nil, 0, fmt.Errorf("row %q has no channel id", rec[col["channel"]])
		}
		var handle *string
		if h := strings.TrimSpace(rec[col["handle"]]); h != "" {
			handle = &h
		}
		chans = append(chans, store.Channel{ID: id, Handle: handle, Title: rec[col["channel"]], DefaultTopicID: &tid})
	}
	return chans, skipped, nil
}

func importChannels(ctx context.Context, d *app.Deps, args []string) error {
	fs := newFlagSet("import-channels")
	path := fs.String("csv", "", "channel sheet (topic,rank,channel,handle,...,channel_id)")
	top := fs.Int("top", defaultChannelsPerTopic, "channels per topic (by rank)")
	if err := fs.Parse(args); err != nil {
		return errUsage
	}
	f, err := os.Open(*path)
	if err != nil {
		return err
	}
	defer f.Close()
	chans, skipped, err := readChannelSheet(f, *top)
	if err != nil {
		return err
	}
	for _, c := range chans {
		if err := d.Store.UpsertChannel(ctx, c); err != nil {
			return fmt.Errorf("channel %s: %w", c.ID, err)
		}
	}
	fmt.Fprintf(stdout, "imported %d channels (top %d per topic, %d rows of retired topics skipped); run `stctl crawl all` to fetch their videos\n",
		len(chans), *top, skipped)
	return nil
}

func crawl(ctx context.Context, d *app.Deps, args []string) error {
	fs := newFlagSet("crawl")
	backfill := fs.Bool("backfill", false, "also queue the channel's best older videos")
	if err := fs.Parse(args); err != nil {
		return errUsage
	}
	if fs.NArg() != 1 {
		return errUsage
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
			fmt.Fprintln(stderr, "crawl failed:", id, err)
		}
	}
	return errors.Join(errs...)
}

// addVideo registers one video (and its channel) and queues it for the edge agent.
func addVideo(ctx context.Context, d *app.Deps, args []string) error {
	if len(args) != 1 {
		return errUsage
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
	fmt.Fprintf(stdout, "queued %s (%s)\n", v.ID, v.Title)
	return nil
}

// importTranscript loads a Groq verbose_json file produced outside the edge agent.
func importTranscript(ctx context.Context, d *app.Deps, args []string) error {
	if len(args) != 2 {
		return errUsage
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
	fmt.Fprintf(stdout, "imported transcript for %s (%d words); run `stctl process %s` or let the worker pick it up\n", args[0], len(t.Words), args[0])
	return nil
}

func status(ctx context.Context, d *app.Deps) error {
	rows, err := d.Store.VideoStatusCounts(ctx)
	if err != nil {
		return err
	}
	for _, r := range rows {
		fmt.Fprintf(stdout, "%-14s %d\n", r.Status, r.Count)
	}
	return nil
}

// exportStatic writes a read-only snapshot (catalog, merged subtitles, dictionary) for
// the web preview, which runs without a backend.
func exportStatic(ctx context.Context, d *app.Deps, args []string) error {
	fs := newFlagSet("export-static")
	out := fs.String("out", "", "output directory")
	lang := fs.String("lang", "vi", "native language")
	if err := fs.Parse(args); err != nil {
		return errUsage
	}
	if *out == "" {
		return errUsage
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
	// AI explain answers pre-generated with `stctl explain-batch` (wave 2).
	explained := 0
	for _, v := range vids {
		n, err := exportExplain(ctx, d, v.ID, *lang, filepath.Join(*out, "explain"))
		if err != nil {
			return fmt.Errorf("%s explain: %w", v.ID, err)
		}
		explained += n
	}
	// Clips (wave 2): every active clip with its video card and cue range.
	clipList, err := d.Store.ExportClips(ctx)
	if err != nil {
		return err
	}
	if err := writeJSON(filepath.Join(*out, "clips.json"), map[string]any{"clips": clipList, "exported_at": time.Now().UTC()}); err != nil {
		return err
	}
	entries, forms, err := d.Store.DictionaryDump(ctx, *lang)
	if err != nil {
		return err
	}
	if err := writeJSON(filepath.Join(*out, "dict."+*lang+".json"), map[string]any{"entries": entries, "forms": forms}); err != nil {
		return err
	}
	fmt.Fprintf(stdout, "exported %d videos, %d clips, %d dictionary entries, %d AI explain answers to %s\n", len(vids), len(clipList), len(entries), explained, *out)
	return nil
}

func writeJSON(path string, v any) error {
	b, err := json.Marshal(v)
	if err != nil {
		return err
	}
	return os.WriteFile(path, b, 0o644)
}

// writeJSONIndent writes v as indented JSON with a final newline.
func writeJSONIndent(path string, v any) error {
	b, err := json.MarshalIndent(v, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(path, append(b, '\n'), 0o644)
}

// importPronunciation loads the Claude-written pronunciation tips (and IPA corrections)
// and the Kokoro audio manifest into dictionary_entries. Audio URLs are base-url + the
// manifest path; the Slow clips are found by convention (us.mp3 -> us-slow.mp3).
func importPronunciation(ctx context.Context, d *app.Deps, args []string) error {
	fs := newFlagSet("import-pronunciation")
	tipsPath := fs.String("tips", "", "tips file (backend/data/pron_tips/<lang>.jsonl)")
	manifestPath := fs.String("manifest", "", "audio manifest.json from tools/tts (optional)")
	base := fs.String("base-url", d.Cfg.AudioBaseURL, "public base URL of the audio root (default $AUDIO_BASE_URL)")
	lang := fs.String("lang", "vi", "native language of the tips")
	dry := fs.Bool("dry-run", false, "validate and report without writing")
	if err := fs.Parse(args); err != nil {
		return errUsage
	}
	if *tipsPath == "" {
		return errUsage
	}
	rows, report, err := pronunciationRows(*tipsPath, *manifestPath, *base)
	if err != nil {
		return err
	}
	fmt.Fprint(stdout, report)
	if *dry {
		fmt.Fprintf(stdout, "dry run: %d entries would be updated\n", len(rows))
		return nil
	}
	updated, missing, err := d.Store.ImportPronunciation(ctx, *lang, rows)
	if err != nil {
		return err
	}
	fmt.Fprintf(stdout, "updated %d %s dictionary entries\n", updated, *lang)
	if len(missing) > 0 {
		fmt.Fprintf(stdout, "%d lemmas have no %s entry (skipped): %s\n", len(missing), *lang, strings.Join(missing, ", "))
	}
	return nil
}

// pronunciationRows joins the tips and the manifest into store updates, plus a short
// human-readable report of what is incomplete.
func pronunciationRows(tipsPath, manifestPath, base string) ([]store.PronUpdate, string, error) {
	f, err := os.Open(tipsPath)
	if err != nil {
		return nil, "", err
	}
	defer f.Close()
	tips, err := pron.ReadTips(f)
	if err != nil {
		return nil, "", fmt.Errorf("%s: %w", tipsPath, err)
	}
	byLemma := map[string]*store.PronUpdate{}
	var order []string
	corrected := 0
	add := func(lemma string) *store.PronUpdate {
		if u, ok := byLemma[lemma]; ok {
			return u
		}
		u := &store.PronUpdate{Lemma: lemma}
		byLemma[lemma] = u
		order = append(order, lemma)
		return u
	}
	for _, t := range tips {
		u := add(t.Lemma)
		u.Tip, u.IPAUS, u.IPAUK = t.Tip, t.IPAUS, t.IPAUK
		u.POS, u.Meaning, u.Definition = t.POS, t.Meaning, t.Definition
		if t.CorrectsMeaning() {
			corrected++
		}
	}
	var b strings.Builder
	fmt.Fprintf(&b, "%d tips, %d meaning corrections\n", len(tips), corrected)
	if manifestPath != "" {
		if base == "" {
			return nil, "", errors.New("-base-url (or AUDIO_BASE_URL) is required with -manifest")
		}
		mf, err := os.Open(manifestPath)
		if err != nil {
			return nil, "", err
		}
		defer mf.Close()
		m, err := pron.ReadManifest(mf)
		if err != nil {
			return nil, "", fmt.Errorf("%s: %w", manifestPath, err)
		}
		var incomplete []string
		withAudio := 0
		for lemma := range m.Entries {
			us, uk, ok := m.Audio(base, lemma)
			if !ok {
				incomplete = append(incomplete, lemma)
				continue
			}
			u := add(lemma)
			u.AudioUS, u.AudioUK = us, uk
			withAudio++
		}
		fmt.Fprintf(&b, "%d lemmas with audio (manifest %s, %d generator failures)\n", withAudio, m.Version, len(m.Failures))
		if len(incomplete) > 0 {
			slices.Sort(incomplete)
			fmt.Fprintf(&b, "%d lemmas without all 4 clips (audio skipped): %s\n", len(incomplete), strings.Join(incomplete, ", "))
		}
	}
	rows := make([]store.PronUpdate, 0, len(order))
	for _, l := range order {
		rows = append(rows, *byLemma[l])
	}
	return rows, b.String(), nil
}

// clips (re)picks the clips of one ready video, or of every ready video, synchronously
// (backfill for videos published before the clips step existed).
func clips(ctx context.Context, d *app.Deps, args []string) error {
	if len(args) != 1 {
		return errUsage
	}
	ids := []string{args[0]}
	if args[0] == "all" {
		var err error
		if ids, err = d.Store.VideoIDsByStatus(ctx, "ready", 100000); err != nil {
			return err
		}
	}
	failed := 0
	for _, id := range ids {
		if err := d.Pipeline.ProcessClips(ctx, id); err != nil {
			if len(ids) == 1 {
				return err
			}
			failed++
			fmt.Fprintf(stderr, "%s: %v\n", id, err)
		}
	}
	fmt.Fprintf(stdout, "clips picked for %d videos (%d failed)\n", len(ids)-failed, failed)
	return nil
}
