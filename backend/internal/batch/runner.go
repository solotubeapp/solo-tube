package batch

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"math"
	"net"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/pipeline"
	"github.com/solotubeapp/solo-tube/backend/internal/punct"
	"github.com/solotubeapp/solo-tube/backend/internal/segment"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/stt"
	"github.com/solotubeapp/solo-tube/backend/internal/translate"
)

// Result is everything the pipeline produced for one video (videos/<id>/result.json).
type Result struct {
	Video       Item      `json:"video"`
	Status      string    `json:"status"` // ready | needs_review
	Reason      string    `json:"reason,omitempty"`
	ProcessedAt time.Time `json:"processed_at"`
	Transcript  struct {
		Model    string  `json:"model"`
		Duration float64 `json:"duration"`
		Words    int     `json:"words"`
	} `json:"transcript"`
	EN TrackEN `json:"en"` // short cut (one line per language)
	VI TrackVI `json:"vi"`
	// Long is the two-line cut with its own translation (Quoc, 2026-12-19). Absent in
	// results made before both cuts existed.
	Long     *LongCut `json:"long,omitempty"`
	Analysis Analysis `json:"analysis"`
}

// TrackEN is the English cue list of one cut.
type TrackEN struct {
	ModelVersion string            `json:"model_version"`
	Cues         []segment.Cue     `json:"cues"`
	QA           pipeline.QAReport `json:"qa"`
}

// TrackVI is the translation of one cut.
type TrackVI struct {
	ModelVersion string            `json:"model_version"`
	Lines        []translate.Line  `json:"lines"`
	QA           pipeline.QAReport `json:"qa"`
	Fixes        int               `json:"fixes"`
	Missing      []int             `json:"missing,omitempty"`
	Usage        llm.Usage         `json:"usage"`
}

// LongCut is the long (up to two lines) cut and its translation.
type LongCut struct {
	EN TrackEN `json:"en"`
	VI TrackVI `json:"vi"`
}

// Analysis mirrors store.VideoAnalysis with JSON names.
type Analysis struct {
	Level     float32            `json:"level"`
	CEFR      string             `json:"cefr"`
	WPM       float32            `json:"wpm"`
	Topics    map[int16]float32  `json:"topics"`
	Tags      map[string]float32 `json:"tags"`
	Features  map[string]any     `json:"features"`
	Embedding []float32          `json:"embedding,omitempty"`
}

// Runner does one scheduled run: translate what is transcribed, transcribe what the
// Groq quota allows, stop when nothing more can be done soon.
type Runner struct {
	Paths Paths
	Store *Store
	Queue Queue
	Media Media
	STT   STT
	// Captions, when set, takes transcripts from creator captions for queued videos
	// marked Captions, before any Whisper work (no Groq quota).
	Captions Captions
	Pipe     *pipeline.Pipeline // LLM, Cfg and Translator are used; Store is not
	Gate     *GeminiGate
	Log      *slog.Logger

	Now   func() time.Time
	Sleep func(ctx context.Context, d time.Duration) error

	MaxRun                  time.Duration // no new video starts after this
	MaxWait                 time.Duration // longest wait for the quota inside a run
	ChunkTarget             float64       // seconds of audio per Whisper request
	ChunkMax                float64
	NoTranscribe, NoProcess bool
	MaxVideos               int // 0 = no limit (new transcriptions per run)
	// MaxBacklog stops caption fetching while this many transcripts wait for
	// translation (Gemini is the slower quota; captions keep for later).
	MaxBacklog int

	triedProcess    map[string]bool
	triedTranscribe map[string]bool
}

// errNoBudget stops the run: the quota needs longer than MaxWait to come back.
type errNoBudget struct {
	what string
	wait time.Duration
}

func (e errNoBudget) Error() string {
	return fmt.Sprintf("%s quota: next request possible in %s", e.what, e.wait.Round(time.Second))
}

// errOffline stops the run without charging the video: YouTube, Groq or Gemini could
// not be reached (network down, timeouts, 5xx).
type errOffline struct{ err error }

func (e errOffline) Error() string { return "offline: " + e.err.Error() }
func (e errOffline) Unwrap() error { return e.err }

// stopsRun reports errors that are nobody's fault and end the run without an attempt.
func stopsRun(ctx context.Context, err error) bool {
	var nb errNoBudget
	var off errOffline
	return errors.As(err, &nb) || errors.As(err, &off) || ctx.Err() != nil
}

// ytdlpNetwork are yt-dlp messages that mean "no network", not "bad video".
var ytdlpNetwork = []string{"Unable to download webpage", "urlopen error", "timed out", "Temporary failure",
	"nodename nor servname", "Connection reset", "Network is unreachable", "HTTP Error 5", "Read timed out",
	"Unable to download API page", "Remote end closed connection"}

// networkError reports whether err looks like a connectivity problem.
func networkError(err error) bool {
	var ne net.Error
	if errors.As(err, &ne) {
		return true
	}
	msg := err.Error()
	for _, p := range ytdlpNetwork {
		if strings.Contains(msg, p) {
			return true
		}
	}
	return false
}

func (r *Runner) now() time.Time {
	if r.Now != nil {
		return r.Now()
	}
	return time.Now()
}

func (r *Runner) sleep(ctx context.Context, d time.Duration) error {
	if r.Sleep != nil {
		return r.Sleep(ctx, d)
	}
	return sleepCtx(ctx, d)
}

func (r *Runner) defaults() {
	if r.MaxRun <= 0 {
		r.MaxRun = 55 * time.Minute
	}
	if r.MaxWait <= 0 {
		r.MaxWait = 40 * time.Minute
	}
	if r.MaxBacklog <= 0 {
		r.MaxBacklog = 30
	}
	if r.ChunkTarget <= 0 {
		r.ChunkTarget = 600
	}
	if r.ChunkMax <= 0 {
		r.ChunkMax = 690
	}
	if r.triedProcess == nil {
		r.triedProcess = map[string]bool{}
	}
	if r.triedTranscribe == nil {
		r.triedTranscribe = map[string]bool{}
	}
}

// Summary is what one run did.
type Summary struct {
	Transcribed, Processed, Skipped, Failed int
	StopReason                              string
}

// Run processes until the quota, the queue or the time is used up.
func (r *Runner) Run(ctx context.Context) (Summary, error) {
	r.defaults()
	clear(r.triedProcess)
	clear(r.triedTranscribe)
	var sum Summary
	start := r.now()
	_ = r.Store.Do(func(st *State) { st.LastRun = start })
	items := map[string]Item{}
	for _, it := range r.Queue.Items {
		items[it.ID] = it
	}
	geminiDown := false
	for {
		if err := ctx.Err(); err != nil {
			sum.StopReason = "cancelled"
			return sum, err
		}
		// 1. Translate transcribed videos first: a transcript waiting is quota already spent.
		if !r.NoProcess && !geminiDown {
			if id := r.nextTranscribed(); id != "" && r.Gate.Remaining() > 0 {
				r.triedProcess[id] = true
				ok, err := r.process(ctx, id, items[id])
				switch {
				case err == nil:
					if ok {
						sum.Processed++
					}
				case errors.Is(err, llm.ErrQuotaExhausted):
					r.Log.Info("gemini quota: translation continues later", "video", id, "err", err.Error())
					geminiDown = true
				case ctx.Err() != nil:
					return sum, ctx.Err()
				case errors.Is(err, llm.ErrTransient) || networkError(err):
					r.Log.Warn("gemini unreachable; translation continues next run", "video", id, "err", err)
					geminiDown = true
				default:
					r.Log.Warn("process failed", "video", id, "err", err)
				}
				continue
			}
		}
		if r.NoTranscribe {
			sum.StopReason = "transcription disabled"
			return sum, nil
		}
		if r.now().Sub(start) > r.MaxRun {
			sum.StopReason = "run time used up"
			return sum, nil
		}
		if r.MaxVideos > 0 && sum.Transcribed+sum.Skipped+sum.Failed >= r.MaxVideos {
			sum.StopReason = "video limit for this run"
			return sum, nil
		}
		// 2. Creator captions: no Groq quota, so they go first while translation keeps up.
		if it, ok := r.nextCaptioned(); ok {
			r.triedTranscribe[it.ID] = true
			err := r.fromCaptions(ctx, it)
			var perm PermanentError
			switch {
			case err == nil:
				sum.Transcribed++
			case ctx.Err() != nil:
				return sum, ctx.Err()
			case stopsRun(ctx, err):
				sum.StopReason = err.Error()
				return sum, nil
			case errors.As(err, &perm):
				sum.Skipped++
			case errors.Is(err, ErrNoCaptions):
				// Back to the Whisper queue, in its place, this run included.
				delete(r.triedTranscribe, it.ID)
			default:
				r.Log.Warn("captions failed", "video", it.ID, "err", err)
				r.Store.View(func(st *State) {
					if v := st.Videos[it.ID]; v != nil && v.NoCaptions {
						delete(r.triedTranscribe, it.ID) // gave up on captions: Whisper may take it now
					}
				})
			}
			continue
		}
		// 3. Transcribe the next video in queue order, when the daily audio quota has room.
		it, ok := r.nextQueued()
		if !ok {
			sum.StopReason = "queue empty"
			return sum, nil
		}
		r.triedTranscribe[it.ID] = true
		if wait := r.groqWait(billable(float64(it.DurationSec)), 1); wait > 0 {
			if wait > r.MaxWait || r.now().Add(wait).Sub(start) > r.MaxRun {
				sum.StopReason = errNoBudget{"groq", wait}.Error()
				return sum, nil
			}
			r.Log.Info("waiting for groq quota", "video", it.ID, "wait", wait.Round(time.Second).String())
			if err := r.sleep(ctx, wait); err != nil {
				return sum, err
			}
		}
		err := r.transcribe(ctx, it)
		var perm PermanentError
		switch {
		case err == nil:
			sum.Transcribed++
		case ctx.Err() != nil:
			return sum, ctx.Err()
		case stopsRun(ctx, err):
			sum.StopReason = err.Error()
			return sum, nil
		case errors.As(err, &perm):
			sum.Skipped++
		default:
			r.Log.Warn("transcription failed", "video", it.ID, "err", err)
			var failed bool
			r.Store.View(func(st *State) { failed = st.Videos[it.ID] != nil && st.Videos[it.ID].Stage == StageFailed })
			if failed {
				sum.Failed++
			}
		}
	}
}

// billable is how many audio seconds Groq counts for one request (at least 10).
func billable(secs float64) float64 { return math.Max(10, math.Ceil(secs)) }

// audioMargin keeps every audio check a little under the quota (rounding on Groq's side).
const audioMargin = 2

// groqWait is how long until `need` audio seconds and n requests fit the daily buckets.
func (r *Runner) groqWait(need float64, n float64) time.Duration {
	now := r.now()
	var w time.Duration
	r.Store.View(func(st *State) {
		w = max(st.GroqDay.Wait(now, need+audioMargin), st.GroqReq.Wait(now, n))
		if st.GroqBlockedUntil.After(now) {
			w = max(w, st.GroqBlockedUntil.Sub(now))
		}
	})
	return w
}

func (r *Runner) nextTranscribed() string {
	// Queue order, then anything else transcribed (a video can leave the queue on reselect).
	var id string
	r.Store.View(func(st *State) {
		for _, it := range r.Queue.Items {
			if v := st.Videos[it.ID]; v != nil && v.Stage == StageTranscribed && !r.triedProcess[it.ID] {
				id = it.ID
				return
			}
		}
		for vid, v := range st.Videos {
			if v.Stage == StageTranscribed && !r.triedProcess[vid] {
				id = vid
				return
			}
		}
	})
	return id
}

// captionPath: the video waits for the caption step, not for Whisper.
func (r *Runner) captionPath(it Item, v *VideoState) bool {
	return r.Captions != nil && it.Captions && (v == nil || !v.NoCaptions)
}

// nextCaptioned is the first queued video with creator captions not fetched yet, while
// fewer than MaxBacklog transcripts wait for translation.
func (r *Runner) nextCaptioned() (Item, bool) {
	if r.Captions == nil {
		return Item{}, false
	}
	var out Item
	found := false
	r.Store.View(func(st *State) {
		waiting := 0
		for _, v := range st.Videos {
			if v.Stage == StageTranscribed {
				waiting++
			}
		}
		if waiting >= r.MaxBacklog {
			return
		}
		for _, it := range r.Queue.Items {
			v := st.Videos[it.ID]
			if (v == nil || v.Stage == "") && r.captionPath(it, v) && !r.triedTranscribe[it.ID] {
				out, found = it, true
				return
			}
		}
	})
	return out, found
}

// nextQueued is the first video in queue order with no stage yet, not tried this run,
// leaving videos with creator captions to the caption step.
func (r *Runner) nextQueued() (Item, bool) {
	var out Item
	found := false
	r.Store.View(func(st *State) {
		for _, it := range r.Queue.Items {
			v := st.Videos[it.ID]
			if (v == nil || v.Stage == "") && !r.captionPath(it, v) && !r.triedTranscribe[it.ID] {
				out, found = it, true
				return
			}
		}
	})
	return out, found
}

// chunkPlan is saved with the finished chunks so a retry cuts the audio the same way.
type chunkPlan struct {
	Duration float64 `json:"duration"`
	Spans    []Span  `json:"spans"`
}

// transcribe downloads, chunks and transcribes one video. Audio lives in a temp folder
// that is removed on return; finished chunks are kept so a crash does not waste quota.
func (r *Runner) transcribe(ctx context.Context, it Item) (err error) {
	log := r.Log.With("video", it.ID)
	// A transcript already on disk (state write lost in a crash) is not paid for twice.
	var existing stt.Transcript
	if readJSON(r.Paths.Transcript(it.ID), &existing) == nil && len(existing.Words) > 0 {
		r.markTranscribed(it.ID, existing.Duration, existing.Model)
		return nil
	}
	defer func() {
		if err == nil || stopsRun(ctx, err) {
			return
		}
		var perm PermanentError
		_ = r.Store.Do(func(st *State) {
			v := st.Video(it.ID)
			v.Attempts++ // booked only once the outcome is known: a crash costs no attempt
			v.LastError = trimTo(err.Error(), 400)
			v.UpdatedAt = r.now()
			switch {
			case errors.As(err, &perm):
				v.Stage = StageSkipped
				st.Day(r.now()).Skipped++
			case v.Attempts >= MaxAttempts:
				v.Stage = StageFailed
				st.Day(r.now()).Failed++
			}
		})
		if errors.As(err, &perm) {
			log.Info("video skipped", "reason", err.Error())
			_ = os.RemoveAll(filepath.Join(r.Paths.VideoDir(it.ID), "parts"))
		}
	}()

	if short, err := r.Media.IsShort(ctx, it.ID); err != nil {
		return errOffline{err}
	} else if short {
		return PermanentError{"served as a YouTube Short"}
	}
	dir, err := os.MkdirTemp("", "solotube-"+it.ID+"-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(dir) // audio is never kept
	src, err := r.Media.Fetch(ctx, it.ID, dir)
	if err != nil {
		if networkError(err) {
			return errOffline{err}
		}
		return err
	}
	audio := filepath.Join(dir, "audio.ogg")
	if err := r.Media.Encode(ctx, src, audio); err != nil {
		return err
	}
	_ = os.Remove(src)
	dur, sil, err := r.Media.Probe(ctx, audio)
	if err != nil {
		return err
	}
	if dur > 45*60 {
		return PermanentError{fmt.Sprintf("audio is %.0f s, longer than allowed", dur)}
	}
	partsDir := filepath.Join(r.Paths.VideoDir(it.ID), "parts")
	planPath := filepath.Join(partsDir, "plan.json")
	var plan chunkPlan
	if readJSON(planPath, &plan) != nil || math.Abs(plan.Duration-dur) > 2 || len(plan.Spans) == 0 {
		_ = os.RemoveAll(partsDir) // no plan, or the audio changed: old chunks do not fit
		plan = chunkPlan{Duration: dur, Spans: PlanChunks(dur, sil, r.ChunkTarget, r.ChunkMax)}
	}
	// Last span ends at the real duration of this download.
	plan.Spans[len(plan.Spans)-1].End = math.Max(plan.Spans[len(plan.Spans)-1].Start+1, dur)
	partPath := func(i int) string { return filepath.Join(partsDir, fmt.Sprintf("%02d.json", i)) }
	// The daily quota must hold the rest of the video before anything is sent.
	need, todo := 0.0, 0
	for i, sp := range plan.Spans {
		if _, err := os.Stat(partPath(i)); err != nil {
			need += billable(sp.Len())
			todo++
		}
	}
	if wait := r.groqWait(need, float64(todo)); wait > 0 {
		if wait > r.MaxWait {
			return errNoBudget{"groq", wait}
		}
		if err := r.sleep(ctx, wait); err != nil {
			return err
		}
	}
	if err := writeJSON(planPath, plan); err != nil {
		return err
	}
	full := stt.Transcript{Model: stt.Model, Language: "en"}
	for i, sp := range plan.Spans {
		var t stt.Transcript
		if readJSON(partPath(i), &t) == nil {
			full.Append(shift(t, sp.Start))
			continue
		}
		chunk := audio
		if len(plan.Spans) > 1 {
			chunk = filepath.Join(dir, fmt.Sprintf("chunk-%02d.ogg", i))
			if err := r.Media.Cut(ctx, audio, chunk, sp.Start, sp.Len()); err != nil {
				return err
			}
		}
		t, err := r.groqCall(ctx, chunk, sp.Len())
		if err != nil {
			return err
		}
		if chunk != audio {
			_ = os.Remove(chunk)
		}
		if err := writeJSON(partPath(i), t); err != nil {
			return err
		}
		full.Append(shift(t, sp.Start))
	}
	full.Duration = dur
	if len(full.Words) == 0 {
		return PermanentError{"no speech found"}
	}
	if err := writeJSON(r.Paths.Transcript(it.ID), full); err != nil {
		return err
	}
	r.markTranscribed(it.ID, dur, full.Model)
	_ = os.RemoveAll(partsDir)
	log.Info("transcribed", "audio_sec", math.Round(dur), "chunks", len(plan.Spans), "words", len(full.Words))
	return nil
}

// fromCaptions makes the transcript from the creator's English captions. A video
// without them is marked NoCaptions and goes back to the Whisper queue.
func (r *Runner) fromCaptions(ctx context.Context, it Item) (err error) {
	var existing stt.Transcript
	if readJSON(r.Paths.Transcript(it.ID), &existing) == nil && len(existing.Words) > 0 {
		r.markTranscribed(it.ID, existing.Duration, existing.Model)
		return nil
	}
	defer func() {
		if err == nil || stopsRun(ctx, err) {
			return
		}
		var perm PermanentError
		_ = r.Store.Do(func(st *State) {
			v := st.Video(it.ID)
			v.LastError, v.UpdatedAt = trimTo(err.Error(), 400), r.now()
			switch {
			case errors.Is(err, ErrNoCaptions):
				v.NoCaptions = true
			case errors.As(err, &perm):
				v.Stage = StageSkipped
				st.Day(r.now()).Skipped++
			default:
				// Captions that fail to load twice are not worth more tries: Whisper next,
				// with its own attempts untouched.
				v.CaptionFails++
				if v.CaptionFails >= 2 {
					v.NoCaptions = true
				}
			}
		})
	}()
	if short, err := r.Media.IsShort(ctx, it.ID); err != nil {
		return errOffline{err}
	} else if short {
		return PermanentError{"served as a YouTube Short"}
	}
	dir, err := os.MkdirTemp("", "solotube-"+it.ID+"-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(dir)
	tr, err := r.Captions.Captions(ctx, it.ID, dir)
	if err != nil {
		if networkError(err) {
			return errOffline{err}
		}
		return err
	}
	if it.DurationSec > 0 {
		tr.Duration = math.Max(tr.Duration, float64(it.DurationSec))
	}
	if err := writeJSON(r.Paths.Transcript(it.ID), tr); err != nil {
		return err
	}
	r.markTranscribed(it.ID, tr.Duration, tr.Model)
	r.Log.Info("captions", "video", it.ID, "words", len(tr.Words), "segments", len(tr.Segments))
	return nil
}

func (r *Runner) markTranscribed(id string, dur float64, model string) {
	done := r.now()
	src := "whisper"
	if model == CaptionModel {
		src = "captions"
	}
	_ = r.Store.Do(func(st *State) {
		v := st.Video(id)
		if v.Stage == StageTranscribed {
			return
		}
		v.Stage, v.AudioSec, v.LastError, v.UpdatedAt, v.Source = StageTranscribed, dur, "", done, src
		st.Day(done).Transcribed++
	})
}

// groqCall sends one chunk when every Groq bucket has room, and books what it used.
// Network trouble and 5xx stop the run (errOffline); 4xx other than 408/429 are the
// file's fault and are not retried.
func (r *Runner) groqCall(ctx context.Context, path string, secs float64) (stt.Transcript, error) {
	need := billable(secs)
	for attempt := 0; ; attempt++ {
		now := r.now()
		var wait time.Duration
		r.Store.View(func(st *State) {
			wait = max(st.GroqHour.Wait(now, need+audioMargin), st.GroqReq.Wait(now, 1),
				st.GroqDay.Wait(now, need+audioMargin))
			if st.GroqBlockedUntil.After(now) {
				wait = max(wait, st.GroqBlockedUntil.Sub(now))
			}
		})
		if wait > r.MaxWait {
			return stt.Transcript{}, errNoBudget{"groq", wait}
		}
		if wait > 0 {
			r.Log.Info("waiting for groq hourly quota", "wait", wait.Round(time.Second).String())
			if err := r.sleep(ctx, wait); err != nil {
				return stt.Transcript{}, err
			}
		}
		t, lim, err := r.STT.Transcribe(ctx, path, "")
		at := r.now()
		var rl *stt.RateLimitError
		var he *stt.HTTPError
		isRL := errors.As(err, &rl)
		isHTTP := errors.As(err, &he)
		// Did Groq possibly do (and bill) the work? Yes on success and on anything
		// ambiguous (timeouts, resets after upload); no on 4xx, 429 and failed dials.
		var op *net.OpError
		dialFailed := errors.As(err, &op) && op.Op == "dial"
		billed := err == nil || (!isRL && !(isHTTP && he.Status < 500) && !dialFailed)
		_ = r.Store.Do(func(st *State) {
			// Trust Groq's own counters when it sends them; otherwise book locally.
			if lim.LimitAudio > 0 && lim.RemainingAudio >= 0 {
				st.GroqHour.Cap, st.GroqHour.PerSec = float64(lim.LimitAudio), float64(lim.LimitAudio)/3600
				st.GroqHour.Set(at, float64(lim.RemainingAudio))
			} else if billed {
				st.GroqHour.Take(at, need)
			}
			if lim.LimitRequests > 0 && lim.RemainingRequests >= 0 {
				st.GroqReq.Cap, st.GroqReq.PerSec = float64(lim.LimitRequests), float64(lim.LimitRequests)/86400
				st.GroqReq.Set(at, float64(lim.RemainingRequests))
			} else if billed || isRL || isHTTP {
				st.GroqReq.Take(at, 1)
			}
			d := st.Day(at)
			if billed {
				st.GroqDay.Take(at, need)
				d.AudioSec += secs
				d.GroqRequests++
			}
			if isRL {
				d.RateLimited++
				if rl.Daily() {
					st.GroqBlockedUntil = at.Add(rl.RetryAfter)
					if strings.Contains(strings.ToLower(rl.Message), "audio") || strings.Contains(rl.Message, "ASD") {
						st.GroqDay.Set(at, 0)
					}
				}
			}
		})
		switch {
		case err == nil:
			return t, nil
		case ctx.Err() != nil:
			return stt.Transcript{}, ctx.Err()
		case isRL:
			r.Log.Warn("groq rate limited", "retry_after", rl.RetryAfter.String(), "daily", rl.Daily(), "msg", trimTo(rl.Message, 200))
			if rl.Daily() || attempt >= 3 || rl.RetryAfter > r.MaxWait {
				return stt.Transcript{}, errNoBudget{"groq", rl.RetryAfter}
			}
			if err := r.sleep(ctx, rl.RetryAfter+time.Second); err != nil {
				return stt.Transcript{}, err
			}
		case isHTTP && he.Status >= 400 && he.Status < 500 && he.Status != 408:
			if he.Status == 400 || he.Status == 413 || he.Status == 415 || he.Status == 422 {
				return stt.Transcript{}, PermanentError{trimTo(err.Error(), 300)}
			}
			return stt.Transcript{}, err // 401/403: key problem, counted, visible in status
		case attempt >= 2:
			return stt.Transcript{}, errOffline{err}
		default:
			r.Log.Warn("groq call failed, retrying", "err", err)
			if err := r.sleep(ctx, time.Duration(15*(attempt+1))*time.Second); err != nil {
				return stt.Transcript{}, err
			}
		}
	}
}

// process cuts, translates, checks and labels one transcribed video. Quota and
// network trouble leave it transcribed, without an attempt, for a later run.
func (r *Runner) process(ctx context.Context, id string, it Item) (bool, error) {
	log := r.Log.With("video", id)
	// A result already on disk (state write lost) is not paid for twice.
	var prev Result
	if readJSON(r.Paths.Result(id), &prev) == nil && prev.Status != "" {
		r.markProcessed(id, prev.Status, prev.Reason, 0)
		return true, nil
	}
	var tr stt.Transcript
	if err := readJSON(r.Paths.Transcript(id), &tr); err != nil {
		return false, r.processFailed(ctx, id, fmt.Errorf("read transcript: %w", err), true)
	}
	if it.ID == "" {
		it.ID = id
	}
	// Restore punctuation where Whisper returned bare runs of words (the cutter needs
	// it to split at natural points). Cached, so a later failure does not pay again.
	segs := tr.Segments
	if punct.Needs(segs) {
		punctPath := filepath.Join(r.Paths.VideoDir(id), "punct.json")
		var cached []segment.Segment
		if readJSON(punctPath, &cached) == nil && len(cached) > 0 {
			segs = cached
		} else {
			if r.Gate.Remaining() < 10 {
				return false, fmt.Errorf("%w: punctuation needs requests, few left today", llm.ErrQuotaExhausted)
			}
			fixed, pst, err := punct.Restore(ctx, r.Pipe.LLM, r.Pipe.Cfg.TranslateModel, segs)
			if err != nil {
				return false, r.processFailed(ctx, id, err, false)
			}
			segs = fixed
			_ = writeJSON(punctPath, segs)
			log.Info("punctuation restored", "groups", pst.Restored, "rejected", pst.Rejected)
		}
	}
	// Both cuts come from the same words; each gets its own translation.
	type cut struct {
		style segment.Style
		cues  []segment.Cue
		enQA  pipeline.QAReport
		res   translate.Result
		trQA  pipeline.QAReport
	}
	cuts := make([]cut, 0, len(segment.Styles))
	est := 3 // classify, plus room for retries
	for _, style := range segment.Styles {
		cues := segment.CutStyle(segs, tr.Words, style)
		if len(cues) == 0 {
			return false, r.processFailed(ctx, id, PermanentError{"no speech found"}, true)
		}
		cuts = append(cuts, cut{style: style, cues: cues, enQA: pipeline.QAOriginal(cues, segs)})
	}
	cachePath := func(style segment.Style) string {
		return filepath.Join(r.Paths.VideoDir(id), "translation-"+string(style)+".json")
	}
	type cacheFile struct {
		Cues   int              `json:"cues"`
		Result translate.Result `json:"result"`
	}
	cached := make([]bool, len(cuts))
	for i, c := range cuts {
		var cf cacheFile
		if readJSON(cachePath(c.style), &cf) == nil && cf.Cues == len(c.cues) && len(cf.Result.Lines) == len(c.cues) {
			cuts[i].res, cached[i] = cf.Result, true
			continue
		}
		// Older builds cached the short cut as translation.json: still good if the cut matches.
		if c.style == segment.Short && readJSON(filepath.Join(r.Paths.VideoDir(id), "translation.json"), &cf) == nil &&
			cf.Cues == len(c.cues) && len(cf.Result.Lines) == len(c.cues) {
			cuts[i].res, cached[i] = cf.Result, true
			continue
		}
		// Rough request count: translate chunks + review chunks.
		est += (len(c.cues)+49)/50 + (len(c.cues)+119)/120
	}
	// Translation is the expensive part: each cut is cached on disk so a later failure
	// (analysis, quota) does not pay for it again. Start only when both fit today.
	if left := r.Gate.Remaining(); left < est {
		return false, fmt.Errorf("%w: need ~%d requests, %d left today", llm.ErrQuotaExhausted, est, left)
	}
	for i, c := range cuts {
		if !cached[i] {
			meta := translate.Meta{Title: it.Title, Channel: it.Channel, Style: c.style}
			denied := r.Gate.Denied()
			res, err := r.Pipe.Translator.Translate(ctx, meta, c.cues, pipeline.NativeLangs)
			if err == nil && r.Gate.Denied() > denied {
				// The cap was hit inside Translate: a fill or review call may have been skipped.
				err = fmt.Errorf("%w: quota ran out during translation", llm.ErrQuotaExhausted)
			}
			if err != nil {
				return false, r.processFailed(ctx, id, fmt.Errorf("%s cut: %w", c.style, err), false)
			}
			if err := writeJSON(cachePath(c.style), cacheFile{Cues: len(c.cues), Result: res}); err != nil {
				return false, err
			}
			cuts[i].res = res
		}
		cuts[i].trQA = pipeline.QATranslation(c.cues, cuts[i].res)
	}
	short := cuts[0]
	v := store.VideoForPipeline{ID: id, Title: it.Title, Description: it.Description, ChannelID: it.ChannelID,
		ChannelTitle: it.Channel, DurationSec: it.DurationSec}
	if it.TopicID > 0 {
		t := it.TopicID
		v.DefaultTopicID = &t
	}
	an, usage, err := r.Pipe.Analyze(ctx, v, short.cues)
	if err != nil {
		return false, r.processFailed(ctx, id, fmt.Errorf("analyze: %w", err), false)
	}
	var trUsage llm.Usage
	for _, c := range cuts {
		trUsage.Add(c.res.Usage)
	}
	an.Features["translate_usage"] = trUsage
	an.Features["classify_usage"] = usage
	an.Features["editor_fixes"] = len(short.res.Fixes)
	an.Features["qa_en"] = short.enQA.Score
	an.Features["qa_tr"] = short.trQA.Score

	out := Result{Video: it, Status: StageReady, ProcessedAt: r.now().UTC()}
	var reasons []string
	for _, c := range cuts {
		if !c.enQA.Publish || !c.trQA.Publish {
			reasons = append(reasons, fmt.Sprintf("%s: QA en=%.2f %s=%.2f", c.style, c.enQA.Score, pipeline.NativeLangs, c.trQA.Score))
		}
	}
	if len(reasons) > 0 {
		out.Status, out.Reason = StageReview, strings.Join(reasons, "; ")
	}
	track := func(c cut) (TrackEN, TrackVI) {
		en := TrackEN{ModelVersion: tr.Model + "+seg1-" + string(c.style), Cues: c.cues, QA: c.enQA}
		vi := TrackVI{ModelVersion: c.res.Model + "/" + c.res.PromptVersion, Lines: c.res.Lines, QA: c.trQA,
			Fixes: len(c.res.Fixes), Missing: c.res.Missing, Usage: c.res.Usage}
		return en, vi
	}
	out.Transcript.Model, out.Transcript.Duration, out.Transcript.Words = tr.Model, tr.Duration, len(tr.Words)
	out.EN, out.VI = track(short)
	if len(cuts) > 1 {
		long := &LongCut{}
		long.EN, long.VI = track(cuts[1])
		out.Long = long
	}
	out.Analysis = Analysis{Level: an.Level, CEFR: an.CEFR, WPM: an.WPM, Topics: an.Topics, Tags: an.Tags,
		Features: an.Features, Embedding: an.Embedding}
	if err := writeJSON(r.Paths.Result(id), out); err != nil {
		return false, err
	}
	tokens := trUsage.Prompt + trUsage.Output + trUsage.Thoughts + usage.Prompt + usage.Output + usage.Thoughts
	r.markProcessed(id, out.Status, out.Reason, tokens)
	for _, c := range cuts {
		_ = os.Remove(cachePath(c.style))
	}
	_ = os.Remove(filepath.Join(r.Paths.VideoDir(id), "translation.json")) // cache of older builds
	_ = os.Remove(filepath.Join(r.Paths.VideoDir(id), "punct.json"))
	log.Info("processed", "status", out.Status, "cues", len(short.cues), "long_cues", len(cuts[len(cuts)-1].cues),
		"level", an.Level, "qa_en", short.enQA.Score, "qa_vi", short.trQA.Score, "fixes", len(short.res.Fixes),
		"missing", len(short.res.Missing))
	return true, nil
}

func (r *Runner) markProcessed(id, status, reason string, tokens int) {
	done := r.now()
	_ = r.Store.Do(func(st *State) {
		vs := st.Video(id)
		if vs.Stage == status {
			return
		}
		vs.Stage, vs.LastError, vs.UpdatedAt = status, reason, done
		d := st.Day(done)
		if status == StageReady {
			d.Ready++
		} else {
			d.NeedsReview++
		}
		d.GeminiTokens += tokens
	})
}

// processFailed books a failed processing attempt. Quota limits, network trouble and
// Gemini overload cost no attempt: the transcript stays and is translated later.
func (r *Runner) processFailed(ctx context.Context, id string, err error, final bool) error {
	if errors.Is(err, llm.ErrQuotaExhausted) || errors.Is(err, llm.ErrTransient) || networkError(err) || ctx.Err() != nil {
		_ = r.Store.Do(func(st *State) { st.Video(id).LastError = trimTo(err.Error(), 400) })
		return err
	}
	var perm PermanentError
	_ = r.Store.Do(func(st *State) {
		v := st.Video(id)
		v.ProcessAttempts++
		v.LastError = trimTo(err.Error(), 400)
		v.UpdatedAt = r.now()
		switch {
		case errors.As(err, &perm):
			v.Stage = StageSkipped
			st.Day(r.now()).Skipped++
		case final || v.ProcessAttempts >= MaxAttempts:
			// The transcript stays on disk; `batch retry ID` puts the video back.
			v.Stage = StageFailed
			st.Day(r.now()).Failed++
		}
	})
	return err
}

// MarshalIndent is exposed for the status command.
func MarshalIndent(v any) string {
	b, _ := json.MarshalIndent(v, "", "  ")
	return string(b)
}
