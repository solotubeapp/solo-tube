// Command batch runs the subtitle pipeline on one home machine, inside the providers'
// free quotas, with no database: results are JSON files in a data folder (see package
// batch). A scheduler (launchd on the Mac) starts `batch run` every hour.
//
//	batch select -csv channels.csv [-top 20] [-per 18]   choose and order the videos
//	batch run [-max-run 55m]                             one scheduled run
//	batch status                                         progress and quota use
//
// Every command takes -data DIR (default ~/SoloTubeData); keys are read from DIR/.env.
package main

import (
	"bufio"
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"sort"
	"strings"
	"syscall"
	"time"
	_ "time/tzdata" // Gemini's quota day is Pacific time, whatever the Mac has installed

	"github.com/solotubeapp/solo-tube/backend/internal/batch"
	"github.com/solotubeapp/solo-tube/backend/internal/config"
	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/pipeline"
	"github.com/solotubeapp/solo-tube/backend/internal/stt"
	"github.com/solotubeapp/solo-tube/backend/internal/translate"
	"github.com/solotubeapp/solo-tube/backend/internal/youtube"
)

func main() {
	if len(os.Args) < 2 {
		usage()
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	var err error
	switch os.Args[1] {
	case "select":
		err = cmdSelect(ctx, os.Args[2:])
	case "run":
		err = cmdRun(ctx, os.Args[2:])
	case "status":
		err = cmdStatus(os.Args[2:])
	case "retry":
		err = cmdRetry(os.Args[2:])
	case "captions":
		err = cmdCaptions(ctx, os.Args[2:])
	default:
		usage()
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "error:", err)
		os.Exit(1)
	}
}

func usage() {
	fmt.Fprintln(os.Stderr, "usage: batch select -csv FILE [-top 20] [-per 18] | run [-max-run 55m] | captions | status | retry ID...|failed   (all take -data DIR)")
	os.Exit(2)
}

func defaultData() string {
	if v := os.Getenv("SOLOTUBE_DATA"); v != "" {
		return v
	}
	home, _ := os.UserHomeDir()
	return filepath.Join(home, "SoloTubeData")
}

// loadEnv reads KEY=VALUE lines; variables already set in the environment win.
func loadEnv(path string) error {
	f, err := os.Open(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		line = strings.TrimPrefix(line, "export ")
		k, v, ok := strings.Cut(line, "=")
		if !ok {
			continue
		}
		k, v = strings.TrimSpace(k), strings.Trim(strings.TrimSpace(v), `"'`)
		if _, set := os.LookupEnv(k); !set {
			os.Setenv(k, v)
		}
	}
	return sc.Err()
}

func cmdSelect(ctx context.Context, args []string) error {
	fs := flag.NewFlagSet("select", flag.ExitOnError)
	data := fs.String("data", defaultData(), "data folder")
	csvPath := fs.String("csv", "", "channel sheet CSV (topic,rank,channel,...,channel_id)")
	top := fs.Int("top", 20, "channels per topic")
	per := fs.Int("per", 18, "videos per channel (most viewed eligible first)")
	window := fs.Int("window", 200, "newest uploads looked at per channel")
	maxMin := fs.Int("max-minutes", 40, "longest video kept")
	_ = fs.Parse(args)
	p := batch.Paths{Root: *data}
	if err := loadEnv(p.Env()); err != nil {
		return err
	}
	key := os.Getenv("YOUTUBE_API_KEY")
	if key == "" || *csvPath == "" {
		return errors.New("need -csv and YOUTUBE_API_KEY")
	}
	f, err := os.Open(*csvPath)
	if err != nil {
		return err
	}
	rows, err := batch.ReadChannels(f, *top)
	f.Close()
	if err != nil {
		return err
	}
	q, errs := batch.Select(ctx, youtube.New(key), rows, batch.SelectOptions{
		PerChannel: *per, Window: *window, MaxDuration: time.Duration(*maxMin) * time.Minute, Workers: 4})
	for _, e := range errs {
		fmt.Fprintln(os.Stderr, "skipped channel:", e)
	}
	if len(q.Items) == 0 {
		return errors.New("no videos selected")
	}
	if err := batch.WriteQueue(p, q); err != nil {
		return err
	}
	var secs int
	for _, it := range q.Items {
		secs += it.DurationSec
	}
	fmt.Printf("queued %d videos from %d channels (%d failed), %.0f hours of audio\n",
		len(q.Items), len(rows)-len(errs), len(errs), float64(secs)/3600)
	return nil
}

func cmdRun(ctx context.Context, args []string) error {
	fs := flag.NewFlagSet("run", flag.ExitOnError)
	data := fs.String("data", defaultData(), "data folder")
	maxRun := fs.Duration("max-run", 55*time.Minute, "no new video starts after this")
	maxWait := fs.Duration("max-wait", 40*time.Minute, "longest wait for quota inside a run")
	maxVideos := fs.Int("max-videos", 0, "new transcriptions per run (0 = no limit)")
	noSTT := fs.Bool("no-transcribe", false, "only translate what is already transcribed")
	noProc := fs.Bool("no-process", false, "only transcribe")
	noCaps := fs.Bool("no-captions", false, "send every video to Whisper, even with creator captions")
	backlog := fs.Int("max-backlog", 30, "stop fetching captions while this many transcripts wait for translation")
	ytdlp := fs.String("yt-dlp", envOr("YTDLP", "yt-dlp"), "yt-dlp binary")
	ffmpeg := fs.String("ffmpeg", envOr("FFMPEG", "ffmpeg"), "ffmpeg binary")
	asd := fs.Float64("groq-audio-per-day", batch.DefaultLimits.GroqAudioPerDay, "Groq audio seconds per day")
	gemDay := fs.Int("gemini-per-day", batch.DefaultLimits.GeminiPerDay, "Gemini generate requests per day")
	_ = fs.Parse(args)
	p := batch.Paths{Root: *data}
	if err := loadEnv(p.Env()); err != nil {
		return err
	}
	log, closeLog, err := openLog(p)
	if err != nil {
		return err
	}
	defer closeLog()
	release, err := batch.Lock(p)
	if errors.Is(err, batch.ErrLocked) {
		log.Info("previous run still going; skipping this one")
		return nil
	}
	if err != nil {
		return err
	}
	defer release()
	if os.Getenv("GROQ_API_KEY") == "" || os.Getenv("GEMINI_API_KEY") == "" {
		return errors.New("GROQ_API_KEY and GEMINI_API_KEY are required (in DATA/.env)")
	}
	limits := batch.DefaultLimits
	limits.GroqAudioPerDay, limits.GeminiPerDay = *asd, *gemDay
	st, err := batch.OpenStore(p, limits, time.Now())
	if err != nil {
		return err
	}
	q, err := batch.ReadQueue(p)
	if err != nil {
		return err
	}
	cfg, err := config.Load()
	if err != nil {
		return err
	}
	gate := &batch.GeminiGate{Store: st, PerDay: limits.GeminiPerDay, TokensPerMinute: 200_000,
		MinInterval: time.Minute / time.Duration(limits.GeminiPerMinute)}
	gem := llm.NewGemini(cfg.GeminiAPIKey)
	gem.HTTP.Transport = gate
	pipe := &pipeline.Pipeline{Cfg: cfg, LLM: gem, Log: log,
		Translator: translate.New(gem, translate.Options{Model: cfg.TranslateModel, ReviewModel: cfg.ReviewModel})}
	media := batch.ExecMedia{YtDlp: *ytdlp, FFmpeg: *ffmpeg, HTTP: &http.Client{Timeout: 20 * time.Second}}
	r := &batch.Runner{
		Paths: p, Store: st, Queue: q, Pipe: pipe, Gate: gate, Log: log,
		Media: media, STT: stt.NewGroq(cfg.GroqAPIKey),
		MaxRun: *maxRun, MaxWait: *maxWait, MaxVideos: *maxVideos, NoTranscribe: *noSTT, NoProcess: *noProc,
		MaxBacklog: *backlog,
	}
	if !*noCaps {
		r.Captions = media
	}
	cleanTemp(log)
	updateYtDlp(ctx, p, *ytdlp, log)
	start := time.Now()
	sum, err := r.Run(ctx)
	log.Info("run finished", "transcribed", sum.Transcribed, "processed", sum.Processed, "skipped", sum.Skipped,
		"failed", sum.Failed, "stop", sum.StopReason, "minutes", time.Since(start).Round(time.Second).Minutes())
	return err
}

// cleanTemp removes audio temp folders left by a run that was killed (power loss);
// the lock guarantees no other run is using them.
func cleanTemp(log *slog.Logger) {
	dirs, _ := filepath.Glob(filepath.Join(os.TempDir(), "solotube-*"))
	for _, d := range dirs {
		if err := os.RemoveAll(d); err == nil {
			log.Info("removed leftover audio", "dir", d)
		}
	}
}

// updateYtDlp runs `yt-dlp -U` at most once a day: YouTube changes often and an old
// yt-dlp fails every download. Failures are logged and ignored.
func updateYtDlp(ctx context.Context, p batch.Paths, bin string, log *slog.Logger) {
	stamp := filepath.Join(p.Root, ".ytdlp-updated")
	if fi, err := os.Stat(stamp); err == nil && time.Since(fi.ModTime()) < 24*time.Hour {
		return
	}
	cctx, cancel := context.WithTimeout(ctx, 2*time.Minute)
	defer cancel()
	out, err := exec.CommandContext(cctx, bin, "-U").CombinedOutput()
	if err != nil {
		log.Warn("yt-dlp update failed", "err", err, "out", strings.TrimSpace(string(out)))
		return
	}
	log.Info("yt-dlp update", "out", strings.TrimSpace(string(out)))
	_ = os.WriteFile(stamp, []byte(time.Now().UTC().Format(time.RFC3339)), 0o644)
}

func envOr(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}

// openLog writes JSON logs to DATA/logs/batch-DATE.log and stdout; logs older than 14 days go.
func openLog(p batch.Paths) (*slog.Logger, func(), error) {
	if err := os.MkdirAll(p.Logs(), 0o755); err != nil {
		return nil, nil, err
	}
	old, _ := filepath.Glob(filepath.Join(p.Logs(), "batch-*.log"))
	for _, f := range old {
		if fi, err := os.Stat(f); err == nil && time.Since(fi.ModTime()) > 14*24*time.Hour {
			_ = os.Remove(f)
		}
	}
	f, err := os.OpenFile(filepath.Join(p.Logs(), "batch-"+time.Now().Format("2006-01-02")+".log"),
		os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o644)
	if err != nil {
		return nil, nil, err
	}
	log := slog.New(slog.NewJSONHandler(io.MultiWriter(os.Stdout, f), nil)).With("service", "batch")
	return log, func() { f.Close() }, nil
}

func cmdStatus(args []string) error {
	fs := flag.NewFlagSet("status", flag.ExitOnError)
	data := fs.String("data", defaultData(), "data folder")
	_ = fs.Parse(args)
	p := batch.Paths{Root: *data}
	st, err := batch.OpenStore(p, batch.DefaultLimits, time.Now())
	if err != nil {
		return err
	}
	q, qerr := batch.ReadQueue(p)
	now := time.Now()
	st.View(func(s *batch.State) {
		counts := map[string]int{}
		var audio, capAudio float64
		capDone := 0
		for _, v := range s.Videos {
			counts[v.Stage]++
			if v.AudioSec > 0 && v.Stage != batch.StageSkipped {
				if v.Source == "captions" {
					capAudio += v.AudioSec
					capDone++
				} else {
					audio += v.AudioSec
				}
			}
		}
		if qerr == nil {
			withCaps := 0
			for _, it := range q.Items {
				if it.Captions {
					withCaps++
				}
			}
			fmt.Printf("queue: %d videos, %d with creator captions (selected %s)\n", len(q.Items), withCaps,
				q.GeneratedAt.Local().Format("2006-01-02 15:04"))
		} else {
			fmt.Println("queue:", qerr)
		}
		fmt.Printf("videos: ready %d, needs_review %d, transcribed %d, skipped %d, failed %d, in progress %d\n",
			counts[batch.StageReady], counts[batch.StageReview], counts[batch.StageTranscribed],
			counts[batch.StageSkipped], counts[batch.StageFailed], counts[""])
		fmt.Printf("audio transcribed so far: %.1f h by Whisper, %.1f h from creator captions (%d videos)\n",
			audio/3600, capAudio/3600, capDone)
		fmt.Printf("groq now: hour %.0f/%.0f s, day %.0f/%.0f s, requests %.0f/%.0f",
			s.GroqHour.Now(now), s.GroqHour.Cap, s.GroqDay.Now(now), s.GroqDay.Cap, s.GroqReq.Now(now), s.GroqReq.Cap)
		if s.GroqBlockedUntil.After(now) {
			fmt.Printf(", blocked until %s", s.GroqBlockedUntil.Local().Format("15:04"))
		}
		fmt.Printf("\ngemini today (%s PT): %d requests, exhausted=%v\n", s.Gemini.Day, s.Gemini.Requests, s.Gemini.Exhausted)
		fmt.Printf("last run: %s\n", s.LastRun.Local().Format("2006-01-02 15:04"))
		days := make([]string, 0, len(s.Days))
		for d := range s.Days {
			days = append(days, d)
		}
		sort.Strings(days)
		if len(days) > 7 {
			days = days[len(days)-7:]
		}
		fmt.Println("day         audio_h  stt_req  transcribed  ready  review  skipped  failed  gemini  429s")
		for _, d := range days {
			x := s.Days[d]
			fmt.Printf("%s  %7.2f  %7d  %11d  %5d  %6d  %7d  %6d  %6d  %4d\n", d, x.AudioSec/3600, x.GroqRequests,
				x.Transcribed, x.Ready, x.NeedsReview, x.Skipped, x.Failed, x.GeminiCalls, x.RateLimited)
		}
	})
	return nil
}

// cmdCaptions marks which queued videos have creator captions (YouTube Data API, one
// call per 50 videos) and moves them to the front of the queue.
func cmdCaptions(ctx context.Context, args []string) error {
	fs := flag.NewFlagSet("captions", flag.ExitOnError)
	data := fs.String("data", defaultData(), "data folder")
	_ = fs.Parse(args)
	p := batch.Paths{Root: *data}
	if err := loadEnv(p.Env()); err != nil {
		return err
	}
	key := os.Getenv("YOUTUBE_API_KEY")
	if key == "" {
		return errors.New("need YOUTUBE_API_KEY")
	}
	release, err := batch.Lock(p) // the queue file must not change under a run
	if err != nil {
		return err
	}
	defer release()
	q, err := batch.ReadQueue(p)
	if err != nil {
		return err
	}
	n, err := batch.AnnotateCaptions(ctx, youtube.New(key), &q)
	if err != nil {
		return err
	}
	if err := batch.WriteQueue(p, q); err != nil {
		return err
	}
	fmt.Printf("%d of %d queued videos have creator captions; moved to the front\n", n, len(q.Items))
	return nil
}

// cmdRetry puts failed videos back: transcribed ones (transcript on disk) go back to
// translation, the others back to the queue.
func cmdRetry(args []string) error {
	fs := flag.NewFlagSet("retry", flag.ExitOnError)
	data := fs.String("data", defaultData(), "data folder")
	_ = fs.Parse(args)
	if fs.NArg() == 0 {
		usage()
	}
	p := batch.Paths{Root: *data}
	release, err := batch.Lock(p)
	if err != nil {
		return err
	}
	defer release()
	st, err := batch.OpenStore(p, batch.DefaultLimits, time.Now())
	if err != nil {
		return err
	}
	want := map[string]bool{}
	for _, a := range fs.Args() {
		want[a] = true
	}
	n := 0
	err = st.Do(func(s *batch.State) {
		for id, v := range s.Videos {
			if !want[id] && !(want["failed"] && v.Stage == batch.StageFailed) {
				continue
			}
			if _, err := os.Stat(p.Transcript(id)); err == nil {
				v.Stage = batch.StageTranscribed
			} else {
				v.Stage = ""
			}
			v.Attempts, v.ProcessAttempts, v.LastError = 0, 0, ""
			n++
		}
	})
	fmt.Printf("%d videos put back\n", n)
	return err
}
