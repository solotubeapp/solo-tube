// Package pipeline turns YouTube videos into bilingual, QA-checked subtitle tracks.
//
// Flow (each video is processed once and shared by every user):
//
//	crawl (Data API metadata, eligibility) -> queued_audio
//	edge agent on a home network: yt-dlp temp audio + Whisper large-v3 (Groq) -> transcribed
//	worker: cut cues -> QA -> translate (Gemini, prompt E) -> QA -> topics/level/tags/embedding
//	        -> dictionary prefill -> ready (or needs_review when QA fails)
//
// Audio never reaches our servers: the edge agent deletes it right after STT.
package pipeline

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"time"

	"github.com/hibiken/asynq"

	"github.com/solotubeapp/solo-tube/backend/internal/config"
	"github.com/solotubeapp/solo-tube/backend/internal/dict"
	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/punct"
	"github.com/solotubeapp/solo-tube/backend/internal/segment"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/translate"
	"github.com/solotubeapp/solo-tube/backend/internal/youtube"
)

// Task type names.
const (
	TaskCrawlChannel   = "channel:crawl"
	TaskCrawlAll       = "channel:crawl_all"
	TaskProcessVideo   = "video:process"
	TaskSweep          = "maintenance:sweep"
	TaskTrending       = "feed:trending"
	TaskNightly        = "maintenance:nightly"
	QueueCritical      = "critical"
	QueueDefault       = "default"
	QueueLow           = "low"
	MaxAudioAttempts   = 4
	NativeLangs        = "vi" // languages translated for every video (others on demand, later)
	crawlUploadsWindow = 200
)

// Pipeline wires the steps together.
type Pipeline struct {
	Cfg        config.Config
	Store      *store.Store
	LLM        llm.Client
	YT         *youtube.Client
	Translator *translate.Translator
	Dict       *dict.Service
	Queue      *asynq.Client
	Log        *slog.Logger
	// OnReady, when set, is called once a video becomes ready for the first time
	// (followers' notifications). Errors are the callee's to log.
	OnReady func(ctx context.Context, videoID string)
}

// CrawlPayload is the payload of TaskCrawlChannel.
type CrawlPayload struct {
	ChannelID string `json:"channel_id"`
	Backfill  bool   `json:"backfill"`
}

// VideoPayload is the payload of TaskProcessVideo.
type VideoPayload struct {
	VideoID string `json:"video_id"`
}

// processLease bounds one processing run; it is longer than the task timeout so a
// live run never loses its lease.
const processLease = 35 * time.Minute

// EnqueueProcess schedules subtitle processing for a transcribed video. Unique keeps
// the same video from being queued twice while a task for it is pending or running;
// the lock is released when that task finishes or is archived, so a video can always
// be queued again later (a fixed task id would block it for the retention period).
// The processing lease in the database is the real guard against concurrent runs.
func (p *Pipeline) EnqueueProcess(ctx context.Context, videoID string) error {
	b, _ := json.Marshal(VideoPayload{VideoID: videoID})
	_, err := p.Queue.EnqueueContext(ctx, asynq.NewTask(TaskProcessVideo, b),
		asynq.Queue(QueueDefault), asynq.Unique(processLease), asynq.MaxRetry(5),
		asynq.Timeout(30*time.Minute))
	if errors.Is(err, asynq.ErrTaskIDConflict) || errors.Is(err, asynq.ErrDuplicateTask) {
		return nil
	}
	return err
}

// EnqueueCrawl schedules a channel crawl.
func (p *Pipeline) EnqueueCrawl(ctx context.Context, channelID string, backfill bool) error {
	b, _ := json.Marshal(CrawlPayload{ChannelID: channelID, Backfill: backfill})
	_, err := p.Queue.EnqueueContext(ctx, asynq.NewTask(TaskCrawlChannel, b),
		asynq.Queue(QueueLow), asynq.Unique(15*time.Minute), asynq.MaxRetry(3), asynq.Timeout(10*time.Minute))
	if errors.Is(err, asynq.ErrTaskIDConflict) || errors.Is(err, asynq.ErrDuplicateTask) {
		return nil
	}
	return err
}

// Register attaches the task handlers to an Asynq mux.
func (p *Pipeline) Register(mux *asynq.ServeMux) {
	mux.HandleFunc(TaskCrawlChannel, p.handleCrawl)
	mux.HandleFunc(TaskCrawlAll, p.handleCrawlAll)
	mux.HandleFunc(TaskProcessVideo, p.handleProcess)
	mux.HandleFunc(TaskSweep, p.handleSweep)
	mux.HandleFunc(TaskTrending, p.handleTrending)
	mux.HandleFunc(TaskNightly, p.handleNightly)
	mux.HandleFunc(TaskClipVideo, p.handleClips) // Clips (wave 2)
}

func (p *Pipeline) handleCrawl(ctx context.Context, t *asynq.Task) error {
	var pl CrawlPayload
	if err := json.Unmarshal(t.Payload(), &pl); err != nil {
		return fmt.Errorf("%w: %v", asynq.SkipRetry, err)
	}
	return p.CrawlChannel(ctx, pl.ChannelID, pl.Backfill)
}

func (p *Pipeline) handleCrawlAll(ctx context.Context, _ *asynq.Task) error {
	ids, err := p.Store.ActiveChannelIDs(ctx)
	if err != nil {
		return err
	}
	for _, id := range ids {
		if err := p.EnqueueCrawl(ctx, id, false); err != nil {
			return err
		}
	}
	return nil
}

// CrawlChannel refreshes channel metadata, records new uploads and queues eligible ones.
// With backfill, the channel's best older videos are queued too (most viewed first).
func (p *Pipeline) CrawlChannel(ctx context.Context, channelID string, backfill bool) error {
	ch, err := p.Store.GetChannel(ctx, channelID)
	if err != nil {
		return fmt.Errorf("load channel %s: %w", channelID, err)
	}
	meta, err := p.YT.ResolveChannel(ctx, channelID)
	if err != nil {
		return err
	}
	handle := &meta.Handle
	if meta.Handle == "" {
		handle = ch.Handle
	}
	if err := p.Store.UpsertChannel(ctx, store.Channel{
		ID: meta.ID, Handle: handle, Title: meta.Title, Description: meta.Description, ThumbnailURL: meta.ThumbnailURL,
		UploadsPlaylistID: meta.UploadsPlaylist, SubscriberCount: meta.Subscribers, VideoCount: meta.Videos,
	}); err != nil {
		return err
	}
	window := 50
	if backfill || ch.LastCrawledAt == nil {
		window = crawlUploadsWindow
	}
	ids, err := p.YT.UploadIDs(ctx, meta.UploadsPlaylist, window)
	if err != nil {
		return err
	}
	vids, err := p.YT.Videos(ctx, ids)
	if err != nil {
		return err
	}
	maxDur := time.Duration(ch.MaxDurationSec) * time.Second
	newEligible := 0
	for _, v := range vids {
		ok, reason := youtube.Eligibility(v, maxDur)
		status := "discovered"
		if !ok {
			status = "rejected"
		}
		inserted, err := p.Store.UpsertVideoMeta(ctx, store.VideoMeta{
			ID: v.ID, ChannelID: meta.ID, Title: v.Title, Description: v.Description, ThumbnailURL: v.ThumbnailURL,
			PublishedAt: v.PublishedAt, DurationSec: int(v.Duration.Seconds()), ViewCount: v.Views, LikeCount: v.Likes,
		}, status, reason)
		if err != nil {
			return err
		}
		// A brand-new upload on an already-crawled channel goes straight to the front of the queue.
		if inserted && ok && ch.LastCrawledAt != nil && time.Since(v.PublishedAt) < 7*24*time.Hour {
			if err := p.Store.QueueVideo(ctx, v.ID, 100); err != nil {
				return err
			}
			newEligible++
		}
	}
	if backfill || ch.LastCrawledAt == nil {
		n, err := p.Store.QueueBackfill(ctx, meta.ID, ch.BackfillLimit)
		if err != nil {
			return err
		}
		newEligible += int(n)
	}
	p.Log.Info("crawled channel", "channel", meta.ID, "title", meta.Title, "videos", len(vids), "queued", newEligible)
	return p.Store.MarkChannelCrawled(ctx, meta.ID)
}

func (p *Pipeline) handleProcess(ctx context.Context, t *asynq.Task) error {
	var pl VideoPayload
	if err := json.Unmarshal(t.Payload(), &pl); err != nil {
		return fmt.Errorf("%w: %v", asynq.SkipRetry, err)
	}
	err := p.ProcessVideo(ctx, pl.VideoID)
	if err != nil {
		retried, _ := asynq.GetRetryCount(ctx)
		maxRetry, _ := asynq.GetMaxRetry(ctx)
		if retried >= maxRetry || errors.Is(err, asynq.SkipRetry) {
			_ = p.Store.MarkProcessFailed(context.WithoutCancel(ctx), pl.VideoID, trim(err.Error(), 500))
		}
	}
	return err
}

// ProcessVideo runs cut -> QA -> translate -> QA -> analyse -> dictionary -> publish for
// one video. Nothing is written until the end, where tracks, analysis and status are
// stored in one transaction; a ready video keeps serving its old subtitles meanwhile.
func (p *Pipeline) ProcessVideo(ctx context.Context, videoID string) error {
	log := p.Log.With("video", videoID)
	claimed, wasReady, err := p.Store.ClaimForProcessing(ctx, videoID, processLease)
	if err != nil {
		return err
	}
	if !claimed {
		log.Info("video not processable now (wrong state or another run holds the lease), skipping")
		return nil
	}
	published := false
	defer func() {
		if !published {
			_ = p.Store.ReleaseProcessLease(context.WithoutCancel(ctx), videoID)
		}
	}()
	v, err := p.Store.GetVideoForPipeline(ctx, videoID)
	if err != nil {
		return err
	}
	tr, err := p.Store.GetTranscript(ctx, videoID)
	if err != nil {
		return fmt.Errorf("%w: transcript: %v", asynq.SkipRetry, err)
	}
	var words []segment.Word
	var segs []segment.Segment
	if err := json.Unmarshal(tr.Words, &words); err != nil {
		return fmt.Errorf("%w: words: %v", asynq.SkipRetry, err)
	}
	if err := json.Unmarshal(tr.Segments, &segs); err != nil {
		return fmt.Errorf("%w: segments: %v", asynq.SkipRetry, err)
	}

	// 1. Restore punctuation where Whisper returned bare runs of words (the cutter
	// needs it to split at natural points), then cut and check the English track.
	if punct.Needs(segs) {
		fixed, st, err := punct.Restore(ctx, p.LLM, p.Cfg.TranslateModel, segs)
		if err != nil {
			return fmt.Errorf("punctuate: %w", err)
		}
		segs = fixed
		log.Info("punctuation restored", "groups", st.Restored, "rejected", st.Rejected, "tokens_in", st.Usage.Prompt, "tokens_out", st.Usage.Output)
	}
	cues := segment.Cut(segs, words)
	enQA := QAOriginal(cues, segs)
	if len(cues) == 0 {
		if wasReady {
			return fmt.Errorf("%w: new transcript has no speech; keeping the published version", asynq.SkipRetry)
		}
		return p.Store.SetVideoStatus(ctx, videoID, "needs_review", "no speech found")
	}
	cuesJSON, _ := json.Marshal(cues)
	issues, _ := json.Marshal(enQA.Issues)
	score := float32(enQA.Score)
	enTrack := store.Track{
		VideoID: videoID, Lang: "en", Kind: "original", Source: tr.Source, ModelVersion: tr.Model + "+seg2",
		Cues: cuesJSON, CueCount: len(cues), QAScore: &score, QAIssues: issues,
	}

	// 2. Translate into every native language served up front.
	meta := translate.Meta{Title: v.Title, Channel: v.ChannelTitle}
	res, err := p.Translator.Translate(ctx, meta, cues, NativeLangs)
	if err != nil {
		return fmt.Errorf("translate: %w", err)
	}
	trQA := QATranslation(cues, res)
	lines, _ := json.Marshal(res.Lines)
	trIssues, _ := json.Marshal(trQA.Issues)
	trScore := float32(trQA.Score)
	trTrack := store.Track{
		VideoID: videoID, Lang: NativeLangs, Kind: "translation", Source: "llm",
		ModelVersion: res.Model + "/" + res.PromptVersion, Cues: lines, CueCount: len(res.Lines),
		QAScore: &trScore, QAIssues: trIssues,
	}

	// 3. Topics, difficulty, tags and embedding.
	an, usage, err := p.Analyze(ctx, v, cues)
	if err != nil {
		return err
	}
	an.Features["translate_usage"] = res.Usage
	an.Features["classify_usage"] = usage
	an.Features["editor_fixes"] = len(res.Fixes)
	an.Features["qa_en"] = enQA.Score
	an.Features["qa_tr"] = trQA.Score

	// 4. Prefill the dictionary for every word in the video so taps are instant.
	texts := make([]string, len(cues))
	for i, c := range cues {
		texts[i] = c.Text
	}
	if missing, err := p.Store.MissingForms(ctx, dict.FormsInText(texts), NativeLangs); err == nil && len(missing) > 0 {
		if err := p.Dict.Generate(ctx, missing, NativeLangs); err != nil {
			log.Warn("dictionary prefill failed (taps will generate on demand)", "err", err, "words", len(missing))
		}
	}

	// 5. Publish or hold for review.
	status, reason, trackStatus := "ready", "", "published"
	if !enQA.Publish || !trQA.Publish {
		status, trackStatus = "needs_review", "needs_review"
		reason = fmt.Sprintf("QA en=%.2f %s=%.2f", enQA.Score, NativeLangs, trQA.Score)
	}
	if wasReady && status != "ready" {
		log.Warn("reprocessed version failed QA; keeping the published one", "reason", reason)
		return nil
	}
	enTrack.Status, trTrack.Status = trackStatus, trackStatus
	if err := p.Store.PublishProcessed(ctx, videoID, []store.Track{enTrack, trTrack}, an, status, reason); err != nil {
		return err
	}
	published = true
	// Clips (wave 2): pick clips from the freshly published subtitles, off the critical path.
	if status == "ready" && p.Queue != nil {
		if err := p.EnqueueClips(ctx, videoID); err != nil {
			log.Warn("enqueue clips failed (run `stctl clips` later)", "err", err)
		}
	}
	if status == "ready" && !wasReady && p.OnReady != nil {
		p.OnReady(ctx, videoID)
	}
	log.Info("video processed", "status", status, "cues", len(cues), "level", an.Level, "qa_en", enQA.Score,
		"qa_tr", trQA.Score, "fixes", len(res.Fixes), "missing", len(res.Missing), "tokens_in", res.Usage.Prompt, "tokens_out", res.Usage.Output)
	return nil
}

func (p *Pipeline) handleSweep(ctx context.Context, _ *asynq.Task) error {
	// Videos left in processing by a crashed worker go back through the queue.
	stuck, err := p.Store.StuckProcessing(ctx, 45*time.Minute)
	if err != nil {
		return err
	}
	for _, id := range stuck {
		if err := p.EnqueueProcess(ctx, id); err != nil {
			return err
		}
	}
	if _, err := p.Store.FailExhaustedAudioJobs(ctx, MaxAudioAttempts); err != nil {
		return err
	}
	for _, table := range []string{store.EventsTable, store.RecRequestsTable} {
		if err := p.Store.EnsureMonthlyPartitions(ctx, table, 2); err != nil {
			return err
		}
	}
	return nil
}

func (p *Pipeline) handleTrending(ctx context.Context, _ *asynq.Task) error {
	if err := p.Store.RecomputeTrending(ctx); err != nil {
		return err
	}
	return p.Store.RecomputeClipPopularity(ctx) // Clips (wave 2)
}

func (p *Pipeline) handleNightly(ctx context.Context, _ *asynq.Task) error {
	if err := p.Store.RefreshPopularity(ctx); err != nil {
		return err
	}
	return p.Store.RefreshLemmaDF(ctx) // channel vocabulary (wave 2): catalog-wide word frequencies
}

func trim(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n]
}
