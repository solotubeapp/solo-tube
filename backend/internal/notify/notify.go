// Package notify tells learners when a channel they follow has a new video ready to
// learn with (English + native subtitles done).
//
// Flow:
//
//	detect:   YouTube WebSub push (/webhooks/youtube/websub) + staggered RSS polling
//	          -> pipeline ingest (eligibility, Shorts/length rules) -> audio queue
//	ready:    pipeline publishes the video -> fan-out: one inbox row per follower
//	deliver:  per user, honouring: notifications on/off, per-channel mute, active hours
//	          (local time, default 8:00-22:00, queued outside), max 3 pushes a day,
//	          several videos of one channel collapsed into one push, overflow batched
//	          into a single summary; dead FCM tokens are removed. Each user has a
//	          next_push_at (push_schedule), so a run reads only users that can receive
//	          something now.
package notify

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"time"

	"github.com/hibiken/asynq"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// Task names.
const (
	TaskIngest  = "notify:ingest"  // new video ids from a channel feed
	TaskFanOut  = "notify:fanout"  // a video became ready
	TaskDeliver = "notify:deliver" // send pending pushes
	TaskSweep   = "notify:sweep"   // fan out anything missed, prune old rows
	TaskWebSub  = "feeds:websub"   // subscribe / renew WebSub leases
	TaskPollRSS = "feeds:rss"      // poll due RSS feeds
	queue       = "default"
	queueLow    = "low"
)

// Ingester adds announced videos to the catalog and queues eligible ones
// (implemented by pipeline.Pipeline).
type Ingester interface {
	IngestVideos(ctx context.Context, channelID string, ids []string) (int, error)
}

// Config tunes detection and delivery.
type Config struct {
	HubURL       string // WebSub hub
	CallbackURL  string // public URL of /webhooks/youtube/websub; empty = WebSub off (RSS only)
	Secret       []byte // master secret; each channel's hub.secret is derived from it
	FeedURL      string // YouTube RSS endpoint
	LeaseSeconds int    // requested WebSub lease
	RenewBefore  time.Duration
	RetryAfter   time.Duration // wait before asking the hub again for one channel
	VerifyWindow time.Duration // the hub must verify a request within this time (< RetryAfter)

	RSSInterval       time.Duration // poll interval without an active WebSub lease
	RSSSafetyInterval time.Duration // poll interval while WebSub is active (safety net)
	FeedMaxAge        time.Duration // feed entries older than this are ignored

	DailyCap       int           // pushes per user per local day
	BatchDelay     time.Duration // wait after a channel's first new video so a burst collapses into one push
	MaxPushAge     time.Duration // older pending notifications are not pushed any more (inbox only)
	NewVideoMaxAge time.Duration // only uploads published this close to their ready time notify
	KeepInbox      time.Duration
}

// DefaultConfig holds the owner's rules and production defaults.
func DefaultConfig() Config {
	return Config{
		HubURL:            "https://pubsubhubbub.appspot.com/subscribe",
		FeedURL:           "https://www.youtube.com/feeds/videos.xml",
		LeaseSeconds:      5 * 24 * 3600,
		RenewBefore:       36 * time.Hour,
		RetryAfter:        2 * time.Hour,
		VerifyWindow:      time.Hour,
		RSSInterval:       30 * time.Minute,
		RSSSafetyInterval: 6 * time.Hour,
		FeedMaxAge:        7 * 24 * time.Hour,
		DailyCap:          3,
		BatchDelay:        10 * time.Minute,
		MaxPushAge:        24 * time.Hour,
		NewVideoMaxAge:    7 * 24 * time.Hour,
		KeepInbox:         90 * 24 * time.Hour,
	}
}

// Service runs detection, fan-out and delivery.
type Service struct {
	Store  *store.Store
	Queue  *asynq.Client
	Ingest Ingester
	Sender Sender // nil: push not configured, notifications stay in the inbox only
	HTTP   *http.Client
	Cfg    Config
	Log    *slog.Logger
	Now    func() time.Time // fixed in tests
}

func (s *Service) now() time.Time {
	if s.Now != nil {
		return s.Now().UTC()
	}
	return time.Now().UTC()
}

func (s *Service) http() *http.Client {
	if s.HTTP != nil {
		return s.HTTP
	}
	return &http.Client{Timeout: 20 * time.Second}
}

// Register attaches the task handlers to an Asynq mux.
func (s *Service) Register(mux *asynq.ServeMux) {
	mux.HandleFunc(TaskIngest, s.handleIngest)
	mux.HandleFunc(TaskFanOut, s.handleFanOut)
	mux.HandleFunc(TaskDeliver, func(ctx context.Context, _ *asynq.Task) error { return s.DeliverAll(ctx) })
	mux.HandleFunc(TaskSweep, func(ctx context.Context, _ *asynq.Task) error { return s.Sweep(ctx) })
	mux.HandleFunc(TaskWebSub, func(ctx context.Context, _ *asynq.Task) error { return s.RenewSubscriptions(ctx) })
	mux.HandleFunc(TaskPollRSS, func(ctx context.Context, _ *asynq.Task) error { return s.PollDue(ctx) })
}

// Periodic lists the scheduled tasks: cron spec, task, uniqueness window.
func Periodic() []struct {
	Spec, Task string
	Unique     time.Duration
} {
	return []struct {
		Spec, Task string
		Unique     time.Duration
	}{
		{"*/5 * * * *", TaskDeliver, 9 * time.Minute},
		{"*/2 * * * *", TaskPollRSS, 9 * time.Minute},
		{"*/30 * * * *", TaskWebSub, 25 * time.Minute},
		{"*/10 * * * *", TaskSweep, 9 * time.Minute},
	}
}

// TaskTimeout bounds every notify task; it is shorter than the uniqueness windows
// above, so two runs of one job never overlap.
const TaskTimeout = 8 * time.Minute

type ingestPayload struct {
	ChannelID string   `json:"channel_id"`
	VideoIDs  []string `json:"video_ids"`
}

type fanOutPayload struct {
	VideoID string `json:"video_id"`
}

func ignoreDup(err error) error {
	if errors.Is(err, asynq.ErrDuplicateTask) || errors.Is(err, asynq.ErrTaskIDConflict) {
		return nil
	}
	return err
}

// EnqueueIngest schedules adding announced videos of a channel.
func (s *Service) EnqueueIngest(ctx context.Context, channelID string, ids []string) error {
	b, _ := json.Marshal(ingestPayload{ChannelID: channelID, VideoIDs: ids})
	_, err := s.Queue.EnqueueContext(ctx, asynq.NewTask(TaskIngest, b), asynq.Queue(queue), asynq.MaxRetry(5),
		asynq.Timeout(2*time.Minute), asynq.Unique(10*time.Minute))
	return ignoreDup(err)
}

// EnqueueFanOut schedules the inbox fan-out of a video that just became ready.
func (s *Service) EnqueueFanOut(ctx context.Context, videoID string) error {
	b, _ := json.Marshal(fanOutPayload{VideoID: videoID})
	_, err := s.Queue.EnqueueContext(ctx, asynq.NewTask(TaskFanOut, b), asynq.Queue(queue), asynq.MaxRetry(10),
		asynq.Timeout(TaskTimeout), asynq.Unique(time.Hour))
	return ignoreDup(err)
}

// EnqueueDeliver schedules a delivery run after delay (the periodic run catches up if
// this one is dropped as a duplicate).
func (s *Service) EnqueueDeliver(ctx context.Context, delay time.Duration) error {
	_, err := s.Queue.EnqueueContext(ctx, asynq.NewTask(TaskDeliver, nil), asynq.Queue(queueLow),
		asynq.ProcessIn(delay), asynq.Timeout(TaskTimeout), asynq.Unique(9*time.Minute), asynq.MaxRetry(1))
	return ignoreDup(err)
}

func (s *Service) handleIngest(ctx context.Context, t *asynq.Task) error {
	var p ingestPayload
	if err := json.Unmarshal(t.Payload(), &p); err != nil {
		return fmt.Errorf("%w: %v", asynq.SkipRetry, err)
	}
	_, err := s.Ingest.IngestVideos(ctx, p.ChannelID, p.VideoIDs)
	return err
}

func (s *Service) handleFanOut(ctx context.Context, t *asynq.Task) error {
	var p fanOutPayload
	if err := json.Unmarshal(t.Payload(), &p); err != nil {
		return fmt.Errorf("%w: %v", asynq.SkipRetry, err)
	}
	n, err := s.FanOut(ctx, p.VideoID)
	if err != nil || n == 0 {
		return err
	}
	return s.EnqueueDeliver(ctx, s.Cfg.BatchDelay)
}

// FanOut gives the followers of a freshly ready video an inbox row. Videos that are not
// new uploads (backfill of old videos, reprocessing) give nobody anything.
func (s *Service) FanOut(ctx context.Context, videoID string) (int, error) {
	now := s.now()
	n, err := s.Store.FanOutVideo(ctx, videoID, now, now.Add(s.Cfg.BatchDelay), s.Cfg.NewVideoMaxAge, 5000)
	if errors.Is(err, store.ErrNotFound) {
		return 0, nil
	}
	if err == nil && n > 0 {
		s.Log.Info("new video fanned out", "video", videoID, "followers", n)
	}
	return n, err
}

// Sweep fans out ready videos the event hook missed (worker crash, admin import) and
// prunes old inbox rows.
func (s *Service) Sweep(ctx context.Context) error {
	ids, err := s.Store.FreshReadyWithoutFanout(ctx, s.now(), 48*time.Hour, s.Cfg.NewVideoMaxAge, 200)
	if err != nil {
		return err
	}
	total := 0
	for _, id := range ids {
		n, err := s.FanOut(ctx, id)
		if err != nil {
			return err
		}
		total += n
	}
	if total > 0 {
		if err := s.EnqueueDeliver(ctx, s.Cfg.BatchDelay); err != nil {
			s.Log.Warn("enqueue delivery", "err", err)
		}
	}
	if _, err := s.Store.PruneNotifications(ctx, s.now(), s.Cfg.KeepInbox); err != nil {
		return err
	}
	return nil
}
