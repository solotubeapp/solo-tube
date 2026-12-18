package batch

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"math"
	"os"
	"path/filepath"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/pipeline"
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
	EN struct {
		ModelVersion string            `json:"model_version"`
		Cues         []segment.Cue     `json:"cues"`
		QA           pipeline.QAReport `json:"qa"`
	} `json:"en"`
	VI struct {
		ModelVersion string            `json:"model_version"`
		Lines        []translate.Line  `json:"lines"`
		QA           pipeline.QAReport `json:"qa"`
		Fixes        int               `json:"fixes"`
		Missing      []int             `json:"missing,omitempty"`
		Usage        llm.Usage         `json:"usage"`
	} `json:"vi"`
	Analysis Analysis `json:"analysis"`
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
	Pipe  *pipeline.Pipeline // LLM, Cfg and Translator are used; Store is not
	Gate  *GeminiGate
	Log   *slog.Logger

	Now   func() time.Time
	Sleep func(ctx context.Context, d time.Duration) error

	MaxRun                  time.Duration // no new video starts after this
	MaxWait                 time.Duration // longest wait for the quota inside a run
	ChunkTarget             float64       // seconds of audio per Whisper request
	ChunkMax                float64
	NoTranscribe, NoProcess bool
	MaxVideos               int // 0 = no limit (new transcriptions per run)

	triedProcess map[string]bool
}

// errNoBudget stops the run: the quota needs longer than MaxWait to come back.
type errNoBudget struct {
	what string
	wait time.Duration
}

func (e errNoBudget) Error() string {
	return fmt.Sprintf("%s quota: next request possible in %s", e.what, e.wait.Round(time.Second))
}

// errOffline stops the run without charging the video: YouTube could not be reached.
type errOffline struct{ err error }

func (e errOffline) Error() string { return "offline: " + e.err.Error() }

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
	if r.ChunkTarget <= 0 {
		r.ChunkTarget = 600
	}
	if r.ChunkMax <= 0 {
		r.ChunkMax = 690
	}
	if r.triedProcess == nil {
		r.triedProcess = map[string]bool{}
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
	var sum Summary
	start := r.now()
	_ = r.Store.Do(func(st *State) { st.LastRun = start })
	items := map[string]Item{}
	for _, it := range r.Queue.Items {
		items[it.ID] = it
	}
	for {
		if err := ctx.Err(); err != nil {
			sum.StopReason = "cancelled"
			return sum, err
		}
		// 1. Translate transcribed videos first: a transcript waiting is quota already spent.
		if !r.NoProcess {
			if id := r.nextTranscribed(); id != "" {
				if r.Gate.Remaining() > 0 {
					r.triedProcess[id] = true
					ok, err := r.process(ctx, id, items[id])
					switch {
					case err != nil && errors.Is(err, llm.ErrQuotaExhausted):
						r.Log.Info("gemini daily quota reached; translation continues tomorrow", "video", id)
					case err != nil:
						r.Log.Warn("process failed", "video", id, "err", err)
					case ok:
						sum.Processed++
					}
					continue
				}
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
		// 2. Transcribe the next video in queue order, when the daily audio quota has room.
		it, ok := r.nextQueued()
		if !ok {
			sum.StopReason = "queue empty"
			return sum, nil
		}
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
		var nb errNoBudget
		var off errOffline
		var perm PermanentError
		switch {
		case err == nil:
			sum.Transcribed++
		case errors.As(err, &nb):
			sum.StopReason = nb.Error()
			return sum, nil
		case errors.As(err, &off):
			sum.StopReason = off.Error()
			return sum, nil
		case errors.As(err, &perm):
			sum.Skipped++
		case ctx.Err() != nil:
			return sum, ctx.Err()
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

func (r *Runner) nextQueued() (Item, bool) {
	var out Item
	found := false
	r.Store.View(func(st *State) {
		for _, it := range r.Queue.Items {
			v := st.Videos[it.ID]
			if v == nil || v.Stage == "" {
				out, found = it, true
				return
			}
		}
	})
	return out, found
}

// transcribe downloads, chunks and transcribes one video. Audio lives in a temp folder
// that is removed on return; finished chunks are kept so a crash does not waste quota.
func (r *Runner) transcribe(ctx context.Context, it Item) (err error) {
	log := r.Log.With("video", it.ID)
	now := r.now()
	_ = r.Store.Do(func(st *State) {
		v := st.Video(it.ID)
		v.Attempts++
		v.UpdatedAt = now
	})
	defer func() {
		if err == nil {
			return
		}
		var nb errNoBudget
		var off errOffline
		if errors.As(err, &nb) || errors.As(err, &off) || ctx.Err() != nil {
			// Not the video's fault: give the attempt back.
			_ = r.Store.Do(func(st *State) {
				if v := st.Video(it.ID); v.Attempts > 0 {
					v.Attempts--
				}
			})
			return
		}
		var perm PermanentError
		_ = r.Store.Do(func(st *State) {
			v := st.Video(it.ID)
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
	spans := PlanChunks(dur, sil, r.ChunkTarget, r.ChunkMax)
	// The daily quota must hold the whole video, or a half-done video would hold audio.
	need := 0.0
	for _, sp := range spans {
		need += billable(sp.Len())
	}
	if wait := r.groqWait(need, float64(len(spans))); wait > 0 {
		if wait > r.MaxWait {
			return errNoBudget{"groq", wait}
		}
		if err := r.sleep(ctx, wait); err != nil {
			return err
		}
	}
	partsDir := filepath.Join(r.Paths.VideoDir(it.ID), "parts")
	full := stt.Transcript{Model: stt.Model, Language: "en"}
	for i, sp := range spans {
		partPath := filepath.Join(partsDir, fmt.Sprintf("%02d-%.1f-%.1f.json", i, sp.Start, sp.End))
		var t stt.Transcript
		if readJSON(partPath, &t) == nil {
			full.Append(shift(t, sp.Start))
			continue
		}
		chunk := audio
		if len(spans) > 1 {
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
		if err := writeJSON(partPath, t); err != nil {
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
	_ = os.RemoveAll(partsDir)
	done := r.now()
	_ = r.Store.Do(func(st *State) {
		v := st.Video(it.ID)
		v.Stage, v.AudioSec, v.LastError, v.UpdatedAt = StageTranscribed, dur, "", done
		st.Day(done).Transcribed++
	})
	log.Info("transcribed", "audio_sec", math.Round(dur), "chunks", len(spans), "words", len(full.Words))
	return nil
}

// groqCall sends one chunk when every Groq bucket has room, and books what it used.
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
		isRL := errors.As(err, &rl)
		_ = r.Store.Do(func(st *State) {
			// Trust Groq's own counters when it sends them; otherwise book locally.
			if lim.LimitAudio > 0 && lim.RemainingAudio >= 0 {
				st.GroqHour.Cap, st.GroqHour.PerSec = float64(lim.LimitAudio), float64(lim.LimitAudio)/3600
				st.GroqHour.Set(at, float64(lim.RemainingAudio))
			} else if err == nil {
				st.GroqHour.Take(at, need)
			}
			if lim.LimitRequests > 0 && lim.RemainingRequests >= 0 {
				st.GroqReq.Cap, st.GroqReq.PerSec = float64(lim.LimitRequests), float64(lim.LimitRequests)/86400
				st.GroqReq.Set(at, float64(lim.RemainingRequests))
			} else if err == nil || isRL {
				st.GroqReq.Take(at, 1)
			}
			d := st.Day(at)
			if err == nil {
				st.GroqDay.Take(at, need)
				d.AudioSec += secs
				d.GroqRequests++
			}
			if isRL {
				d.RateLimited++
				if rl.Daily() {
					st.GroqBlockedUntil = at.Add(rl.RetryAfter)
					st.GroqDay.Set(at, 0)
				}
			}
		})
		if err == nil {
			return t, nil
		}
		if isRL {
			r.Log.Warn("groq rate limited", "retry_after", rl.RetryAfter.String(), "daily", rl.Daily(), "msg", trimTo(rl.Message, 200))
			if rl.Daily() || attempt >= 3 || rl.RetryAfter > r.MaxWait {
				return stt.Transcript{}, errNoBudget{"groq", rl.RetryAfter}
			}
			if err := r.sleep(ctx, rl.RetryAfter+time.Second); err != nil {
				return stt.Transcript{}, err
			}
			continue
		}
		if attempt >= 2 || ctx.Err() != nil {
			return stt.Transcript{}, err
		}
		r.Log.Warn("groq call failed, retrying", "err", err)
		if err := r.sleep(ctx, time.Duration(10*(attempt+1))*time.Second); err != nil {
			return stt.Transcript{}, err
		}
	}
}

// process cuts, translates, checks and labels one transcribed video. A run cut short by
// the Gemini quota leaves the video transcribed for the next day, without an attempt.
func (r *Runner) process(ctx context.Context, id string, it Item) (bool, error) {
	log := r.Log.With("video", id)
	var tr stt.Transcript
	if err := readJSON(r.Paths.Transcript(id), &tr); err != nil {
		return false, r.processFailed(id, fmt.Errorf("read transcript: %w", err), true)
	}
	if it.ID == "" {
		it.ID = id
	}
	cues := segment.Cut(tr.Segments, tr.Words)
	if len(cues) == 0 {
		return false, r.processFailed(id, PermanentError{"no speech found"}, true)
	}
	// Rough request count: translate chunks + review chunks + classify, plus room for retries.
	est := (len(cues)+49)/50 + (len(cues)+119)/120 + 1 + 3
	if left := r.Gate.Remaining(); left < est {
		return false, fmt.Errorf("%w: need ~%d requests, %d left today", llm.ErrQuotaExhausted, est, left)
	}
	enQA := pipeline.QAOriginal(cues, tr.Segments)
	meta := translate.Meta{Title: it.Title, Channel: it.Channel}
	res, err := r.Pipe.Translator.Translate(ctx, meta, cues, pipeline.NativeLangs)
	if err == nil && r.Gate.Remaining() == 0 {
		// The cap was hit inside Translate: fill or review may have been skipped.
		err = fmt.Errorf("%w: quota ran out during translation", llm.ErrQuotaExhausted)
	}
	if err != nil {
		return false, r.processFailed(id, err, false)
	}
	trQA := pipeline.QATranslation(cues, res)
	v := store.VideoForPipeline{ID: id, Title: it.Title, Description: it.Description, ChannelID: it.ChannelID,
		ChannelTitle: it.Channel, DurationSec: it.DurationSec}
	if it.TopicID > 0 {
		t := it.TopicID
		v.DefaultTopicID = &t
	}
	an, usage, err := r.Pipe.Analyze(ctx, v, cues)
	if err != nil {
		return false, r.processFailed(id, fmt.Errorf("analyze: %w", err), false)
	}
	an.Features["translate_usage"] = res.Usage
	an.Features["classify_usage"] = usage
	an.Features["editor_fixes"] = len(res.Fixes)
	an.Features["qa_en"] = enQA.Score
	an.Features["qa_tr"] = trQA.Score

	out := Result{Video: it, Status: StageReady, ProcessedAt: r.now().UTC()}
	if !enQA.Publish || !trQA.Publish {
		out.Status = StageReview
		out.Reason = fmt.Sprintf("QA en=%.2f %s=%.2f", enQA.Score, pipeline.NativeLangs, trQA.Score)
	}
	out.Transcript.Model, out.Transcript.Duration, out.Transcript.Words = tr.Model, tr.Duration, len(tr.Words)
	out.EN.ModelVersion, out.EN.Cues, out.EN.QA = tr.Model+"+seg1", cues, enQA
	out.VI.ModelVersion, out.VI.Lines, out.VI.QA = res.Model+"/"+res.PromptVersion, res.Lines, trQA
	out.VI.Fixes, out.VI.Missing, out.VI.Usage = len(res.Fixes), res.Missing, res.Usage
	out.Analysis = Analysis{Level: an.Level, CEFR: an.CEFR, WPM: an.WPM, Topics: an.Topics, Tags: an.Tags,
		Features: an.Features, Embedding: an.Embedding}
	if err := writeJSON(r.Paths.Result(id), out); err != nil {
		return false, err
	}
	done := r.now()
	_ = r.Store.Do(func(st *State) {
		vs := st.Video(id)
		vs.Stage, vs.LastError, vs.UpdatedAt = out.Status, out.Reason, done
		d := st.Day(done)
		if out.Status == StageReady {
			d.Ready++
		} else {
			d.NeedsReview++
		}
		d.GeminiTokens += res.Usage.Prompt + res.Usage.Output + res.Usage.Thoughts + usage.Prompt + usage.Output + usage.Thoughts
	})
	log.Info("processed", "status", out.Status, "cues", len(cues), "level", an.Level, "qa_en", enQA.Score,
		"qa_vi", trQA.Score, "fixes", len(res.Fixes), "missing", len(res.Missing))
	return true, nil
}

// processFailed books a failed processing attempt. Quota errors cost no attempt.
func (r *Runner) processFailed(id string, err error, final bool) error {
	if errors.Is(err, llm.ErrQuotaExhausted) {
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
