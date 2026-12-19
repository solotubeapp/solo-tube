package store

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/pgvector/pgvector-go"
)

// Topic is one of the user-facing topics.
type Topic struct {
	ID   int16  `json:"id"`
	Slug string `json:"slug"`
	Name string `json:"name"`
}

// MaxTopicID is the highest topic id ever assigned (migration 00001). Ids are never
// reused: a dropped topic is retired (topics.retired_at), not deleted.
const MaxTopicID = 10

// RetiredTopicTV is "TV Shows", retired by migration 00016.
const RetiredTopicTV int16 = 7

// retiredTopics mirrors topics.retired_at (a test checks they agree), so handlers can
// validate topic ids without a query.
var retiredTopics = map[int16]bool{RetiredTopicTV: true}

// ActiveTopic reports whether id names a topic that is offered today: known and not retired.
func ActiveTopic(id int16) bool {
	return id >= 1 && id <= MaxTopicID && !retiredTopics[id]
}

// Topics lists the active topics in display order (retired ones are left out).
func (s *Store) Topics(ctx context.Context) ([]Topic, error) {
	rows, err := s.Pool.Query(ctx, `SELECT id, slug, name FROM topics WHERE retired_at IS NULL ORDER BY sort_order`)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowToStructByPos[Topic])
}

// Channel is a YouTube channel in the catalog.
type Channel struct {
	ID                string     `json:"id"`
	Handle            *string    `json:"handle"`
	Title             string     `json:"title"`
	Description       string     `json:"description,omitempty"`
	ThumbnailURL      string     `json:"thumbnail_url"`
	UploadsPlaylistID string     `json:"-"`
	SubscriberCount   int64      `json:"subscriber_count"`
	VideoCount        int64      `json:"video_count"`
	DefaultTopicID    *int16     `json:"default_topic_id,omitempty"`
	MaxDurationSec    int        `json:"-"`
	BackfillLimit     int        `json:"-"`
	Status            string     `json:"-"`
	LastCrawledAt     *time.Time `json:"-"`
}

// UpsertChannel inserts or refreshes channel metadata (admin seeding / weekly refresh).
func (s *Store) UpsertChannel(ctx context.Context, c Channel) error {
	_, err := s.Pool.Exec(ctx, `
		INSERT INTO channels (id, handle, title, description, thumbnail_url, uploads_playlist_id, subscriber_count,
		                      video_count, default_topic_id, metadata_refreshed_at)
		VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, now())
		ON CONFLICT (id) DO UPDATE SET
			handle = COALESCE(EXCLUDED.handle, channels.handle), title = EXCLUDED.title,
			description = EXCLUDED.description, thumbnail_url = EXCLUDED.thumbnail_url,
			uploads_playlist_id = EXCLUDED.uploads_playlist_id, subscriber_count = EXCLUDED.subscriber_count,
			video_count = EXCLUDED.video_count,
			default_topic_id = COALESCE(EXCLUDED.default_topic_id, channels.default_topic_id),
			metadata_refreshed_at = now(), updated_at = now()`,
		c.ID, c.Handle, c.Title, c.Description, c.ThumbnailURL, c.UploadsPlaylistID, c.SubscriberCount, c.VideoCount, c.DefaultTopicID)
	return err
}

// GetChannel loads one channel.
func (s *Store) GetChannel(ctx context.Context, id string) (Channel, error) {
	var c Channel
	err := s.Pool.QueryRow(ctx, `
		SELECT id, handle, title, description, thumbnail_url, uploads_playlist_id, subscriber_count, video_count,
		       default_topic_id, max_duration_sec, backfill_limit, status, last_crawled_at
		FROM channels WHERE id = $1`, id).Scan(&c.ID, &c.Handle, &c.Title, &c.Description, &c.ThumbnailURL,
		&c.UploadsPlaylistID, &c.SubscriberCount, &c.VideoCount, &c.DefaultTopicID, &c.MaxDurationSec,
		&c.BackfillLimit, &c.Status, &c.LastCrawledAt)
	return c, notFound(err)
}

// ActiveChannelIDs lists channels to crawl.
func (s *Store) ActiveChannelIDs(ctx context.Context) ([]string, error) {
	rows, err := s.Pool.Query(ctx, `SELECT id FROM channels WHERE status = 'active' ORDER BY last_crawled_at NULLS FIRST`)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowTo[string])
}

// MarkChannelCrawled stamps the crawl time.
func (s *Store) MarkChannelCrawled(ctx context.Context, id string) error {
	_, err := s.Pool.Exec(ctx, `UPDATE channels SET last_crawled_at = now() WHERE id = $1`, id)
	return err
}

// VideoMeta is what the crawler knows about a video from the YouTube Data API.
type VideoMeta struct {
	ID           string
	ChannelID    string
	Title        string
	Description  string
	ThumbnailURL string
	PublishedAt  time.Time
	DurationSec  int
	ViewCount    int64
	LikeCount    int64
}

// UpsertVideoMeta inserts a discovered video or refreshes its metadata. Status is only
// set on insert; the pipeline owns status afterwards. Returns true when it was new.
func (s *Store) UpsertVideoMeta(ctx context.Context, v VideoMeta, status, reason string) (bool, error) {
	var inserted bool
	err := s.Pool.QueryRow(ctx, `
		INSERT INTO videos (id, channel_id, title, description, thumbnail_url, published_at, duration_sec,
		                    view_count, like_count, status, status_reason)
		VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11)
		ON CONFLICT (id) DO UPDATE SET
			title = EXCLUDED.title, description = EXCLUDED.description, thumbnail_url = EXCLUDED.thumbnail_url,
			view_count = EXCLUDED.view_count, like_count = EXCLUDED.like_count,
			metadata_refreshed_at = now(), updated_at = now()
		RETURNING (xmax = 0)`,
		v.ID, v.ChannelID, v.Title, v.Description, v.ThumbnailURL, v.PublishedAt, v.DurationSec,
		v.ViewCount, v.LikeCount, status, reason).Scan(&inserted)
	return inserted, err
}

// SetVideoStatus moves a video to a new pipeline status.
func (s *Store) SetVideoStatus(ctx context.Context, id, status, reason string) error {
	_, err := s.Pool.Exec(ctx, `
		UPDATE videos SET status = $2, status_reason = $3, lease_owner = NULL, lease_expires_at = NULL,
		       ready_at = CASE WHEN $2 = 'ready' THEN COALESCE(ready_at, now()) ELSE ready_at END,
		       updated_at = now()
		WHERE id = $1`, id, status, reason)
	return err
}

// QueueBackfill marks the best N discovered videos of a channel for processing
// (most viewed first, as the plan's backfill order says).
func (s *Store) QueueBackfill(ctx context.Context, channelID string, n int) (int64, error) {
	tag, err := s.Pool.Exec(ctx, `
		UPDATE videos SET status = 'queued_audio', priority = 10, updated_at = now()
		WHERE id IN (
			SELECT id FROM videos WHERE channel_id = $1 AND status = 'discovered'
			ORDER BY view_count DESC LIMIT GREATEST(0, $2 - (
				SELECT count(*) FROM videos WHERE channel_id = $1 AND status NOT IN ('discovered', 'rejected'))))`,
		channelID, n)
	return tag.RowsAffected(), err
}

// QueueVideo puts one video in the audio queue with a priority (new uploads jump ahead).
func (s *Store) QueueVideo(ctx context.Context, id string, priority int) error {
	_, err := s.Pool.Exec(ctx, `
		UPDATE videos SET status = 'queued_audio', priority = $2, attempts = 0, updated_at = now()
		WHERE id = $1 AND status IN ('discovered', 'failed', 'needs_review', 'queued_audio')`, id, priority)
	return err
}

// LeasedVideo is a job handed to the edge agent.
type LeasedVideo struct {
	ID          string `json:"id"`
	Title       string `json:"title"`
	ChannelID   string `json:"channel_id"`
	DurationSec int    `json:"duration_sec"`
	Attempt     int    `json:"attempt"`
}

// LeaseAudioJob atomically hands out the next queued video to an edge agent. Expired
// leases (agent crashed) become available again.
func (s *Store) LeaseAudioJob(ctx context.Context, owner string, ttl time.Duration, maxAttempts int) (*LeasedVideo, error) {
	var v LeasedVideo
	err := s.Pool.QueryRow(ctx, `
		UPDATE videos SET lease_owner = $1, lease_expires_at = now() + $2::interval, attempts = attempts + 1, updated_at = now()
		WHERE id = (
			SELECT id FROM videos
			WHERE status = 'queued_audio' AND attempts < $3
			  AND (lease_expires_at IS NULL OR lease_expires_at < now())
			ORDER BY priority DESC, published_at DESC
			LIMIT 1 FOR UPDATE SKIP LOCKED)
		RETURNING id, title, channel_id, duration_sec, attempts`,
		owner, fmt.Sprintf("%d seconds", int(ttl.Seconds())), maxAttempts).Scan(&v.ID, &v.Title, &v.ChannelID, &v.DurationSec, &v.Attempt)
	if err != nil {
		if err = notFound(err); err == ErrNotFound {
			return nil, nil
		}
		return nil, err
	}
	return &v, nil
}

// FailAudioJobs marks videos that used up all attempts as failed.
func (s *Store) FailExhaustedAudioJobs(ctx context.Context, maxAttempts int) (int64, error) {
	tag, err := s.Pool.Exec(ctx, `
		UPDATE videos SET status = 'failed', status_reason = 'audio/STT failed ' || attempts || ' times', updated_at = now()
		WHERE status = 'queued_audio' AND attempts >= $1 AND (lease_expires_at IS NULL OR lease_expires_at < now())`, maxAttempts)
	return tag.RowsAffected(), err
}

// ReleaseLease returns a job to the queue (with an error note) when the agent gives up.
func (s *Store) ReleaseLease(ctx context.Context, id, owner, reason string, permanent bool) error {
	status := "queued_audio"
	if permanent {
		status = "rejected"
	}
	tag, err := s.Pool.Exec(ctx, `
		UPDATE videos SET status = $3, status_reason = $4, lease_owner = NULL, lease_expires_at = NULL, updated_at = now()
		WHERE id = $1 AND lease_owner = $2`, id, owner, status, reason)
	if err == nil && tag.RowsAffected() == 0 {
		return ErrNotFound
	}
	return err
}

// SaveTranscript stores the raw STT output and moves the video to 'transcribed'.
// owner must hold the lease; an empty owner is an admin import (stctl) and skips that check.
func (s *Store) SaveTranscript(ctx context.Context, videoID, owner, source, model, lang string, words, segments any) error {
	w, err := json.Marshal(words)
	if err != nil {
		return err
	}
	sg, err := json.Marshal(segments)
	if err != nil {
		return err
	}
	return s.Tx(ctx, func(tx pgx.Tx) error {
		tag, err := tx.Exec(ctx, `
			UPDATE videos SET status = 'transcribed', status_reason = '', lease_owner = NULL, lease_expires_at = NULL, updated_at = now()
			WHERE id = $1 AND ($2 = '' OR lease_owner = $2)`, videoID, owner)
		if err != nil {
			return err
		}
		if tag.RowsAffected() == 0 {
			return ErrNotFound // lease lost: another agent owns it now
		}
		_, err = tx.Exec(ctx, `
			INSERT INTO transcripts (video_id, source, model, language, words, segments) VALUES ($1, $2, $3, $4, $5, $6)
			ON CONFLICT (video_id) DO UPDATE SET source = EXCLUDED.source, model = EXCLUDED.model,
				language = EXCLUDED.language, words = EXCLUDED.words, segments = EXCLUDED.segments, created_at = now()`,
			videoID, source, model, lang, w, sg)
		return err
	})
}

// Transcript is a stored STT result.
type Transcript struct {
	VideoID  string
	Source   string
	Model    string
	Language string
	Words    json.RawMessage
	Segments json.RawMessage
}

// GetTranscript loads the raw transcript.
func (s *Store) GetTranscript(ctx context.Context, videoID string) (Transcript, error) {
	var t Transcript
	err := s.Pool.QueryRow(ctx, `SELECT video_id, source, model, language, words, segments FROM transcripts WHERE video_id = $1`, videoID).
		Scan(&t.VideoID, &t.Source, &t.Model, &t.Language, &t.Words, &t.Segments)
	return t, notFound(err)
}

// ClaimForProcessing takes the processing lease of a video. A video that is not yet
// ready moves to 'processing'; a ready video stays ready (and visible) while it is
// reprocessed, and its new tracks replace the old ones only on success (see
// PublishProcessed). wasReady reports which case applies.
func (s *Store) ClaimForProcessing(ctx context.Context, id string, lease time.Duration) (claimed, wasReady bool, err error) {
	err = s.Pool.QueryRow(ctx, `
		UPDATE videos SET
			status = CASE WHEN status = 'ready' THEN status ELSE 'processing' END,
			process_lease_until = now() + $2::interval, updated_at = now()
		WHERE id = $1 AND status IN ('transcribed', 'processing', 'needs_review', 'failed', 'ready')
		  AND (process_lease_until IS NULL OR process_lease_until < now())
		RETURNING status = 'ready'`, id, fmt.Sprintf("%d seconds", int(lease.Seconds()))).Scan(&wasReady)
	if errors.Is(err, pgx.ErrNoRows) {
		return false, false, nil
	}
	return err == nil, wasReady, err
}

// ReleaseProcessLease ends a processing run's lease.
func (s *Store) ReleaseProcessLease(ctx context.Context, id string) error {
	_, err := s.Pool.Exec(ctx, `UPDATE videos SET process_lease_until = NULL WHERE id = $1`, id)
	return err
}

// MarkProcessFailed records a failed processing run. A video that is already ready
// keeps serving its previous subtitles.
func (s *Store) MarkProcessFailed(ctx context.Context, id, reason string) error {
	_, err := s.Pool.Exec(ctx, `
		UPDATE videos SET status = CASE WHEN status = 'ready' THEN status ELSE 'failed' END,
		       status_reason = $2, process_lease_until = NULL, updated_at = now()
		WHERE id = $1`, id, reason)
	return err
}

// PublishProcessed stores the result of a processing run in one transaction: the
// tracks, the analysis and the new video status. Readers see either the old version
// or the new one, never a half-written mix.
func (s *Store) PublishProcessed(ctx context.Context, videoID string, tracks []Track, a VideoAnalysis, status, reason string) error {
	return s.Tx(ctx, func(tx pgx.Tx) error {
		for _, t := range tracks {
			if err := saveTrack(ctx, tx, t); err != nil {
				return err
			}
		}
		if err := saveAnalysis(ctx, tx, videoID, a); err != nil {
			return err
		}
		_, err := tx.Exec(ctx, `
			UPDATE videos SET status = $2, status_reason = $3, lease_owner = NULL, lease_expires_at = NULL,
			       process_lease_until = NULL,
			       ready_at = CASE WHEN $2 = 'ready' THEN COALESCE(ready_at, now()) ELSE ready_at END,
			       updated_at = now()
			WHERE id = $1`, videoID, status, reason)
		return err
	})
}

// Track is one subtitle track.
type Track struct {
	VideoID      string
	Lang         string
	Kind         string
	Source       string
	ModelVersion string
	Cues         json.RawMessage
	CueCount     int
	QAScore      *float32
	QAIssues     json.RawMessage
	Status       string
	Revision     int
	UpdatedAt    time.Time
}

// SaveTrack upserts a subtitle track, bumping its revision.
func (s *Store) SaveTrack(ctx context.Context, t Track) error {
	return saveTrack(ctx, s.Pool, t)
}

type execer interface {
	Exec(ctx context.Context, sql string, args ...any) (pgconn.CommandTag, error)
}

func saveTrack(ctx context.Context, db execer, t Track) error {
	if t.QAIssues == nil {
		t.QAIssues = json.RawMessage(`[]`)
	}
	_, err := db.Exec(ctx, `
		INSERT INTO subtitle_tracks (video_id, lang, kind, source, model_version, cues, cue_count, qa_score, qa_issues, status)
		VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)
		ON CONFLICT (video_id, lang) DO UPDATE SET kind = EXCLUDED.kind, source = EXCLUDED.source,
			model_version = EXCLUDED.model_version, cues = EXCLUDED.cues, cue_count = EXCLUDED.cue_count,
			qa_score = EXCLUDED.qa_score, qa_issues = EXCLUDED.qa_issues, status = EXCLUDED.status,
			revision = subtitle_tracks.revision + 1, updated_at = now()`,
		t.VideoID, t.Lang, t.Kind, t.Source, t.ModelVersion, t.Cues, t.CueCount, t.QAScore, t.QAIssues, t.Status)
	return err
}

// SetTrackStatus moves a track to draft / needs_review / published.
func (s *Store) SetTrackStatus(ctx context.Context, videoID, lang, status string) error {
	_, err := s.Pool.Exec(ctx, `UPDATE subtitle_tracks SET status = $3, updated_at = now() WHERE video_id = $1 AND lang = $2`,
		videoID, lang, status)
	return err
}

// GetTrack loads one track.
func (s *Store) GetTrack(ctx context.Context, videoID, lang string) (Track, error) {
	var t Track
	err := s.Pool.QueryRow(ctx, `
		SELECT video_id, lang, kind, source, model_version, cues, cue_count, qa_score, qa_issues, status, revision, updated_at
		FROM subtitle_tracks WHERE video_id = $1 AND lang = $2`, videoID, lang).Scan(
		&t.VideoID, &t.Lang, &t.Kind, &t.Source, &t.ModelVersion, &t.Cues, &t.CueCount, &t.QAScore, &t.QAIssues,
		&t.Status, &t.Revision, &t.UpdatedAt)
	return t, notFound(err)
}

// VideoAnalysis is what the pipeline computes about a video's content.
type VideoAnalysis struct {
	Level     float32
	CEFR      string
	WPM       float32
	Features  map[string]any
	Topics    map[int16]float32
	Tags      map[string]float32
	Embedding []float32
}

// SaveAnalysis stores level, topics, tags and embedding in one transaction.
func (s *Store) SaveAnalysis(ctx context.Context, videoID string, a VideoAnalysis) error {
	return s.Tx(ctx, func(tx pgx.Tx) error { return saveAnalysis(ctx, tx, videoID, a) })
}

func saveAnalysis(ctx context.Context, tx pgx.Tx, videoID string, a VideoAnalysis) error {
	feat, err := json.Marshal(a.Features)
	if err != nil {
		return err
	}
	var emb any
	if len(a.Embedding) > 0 {
		emb = pgvector.NewVector(a.Embedding)
	}
	if _, err := tx.Exec(ctx, `
		UPDATE videos SET level = $2, cefr = $3, words_per_minute = $4, features = $5,
		       embedding = COALESCE($6, embedding), updated_at = now()
		WHERE id = $1`, videoID, a.Level, a.CEFR, a.WPM, feat, emb); err != nil {
		return err
	}
	if len(a.Topics) > 0 {
		if _, err := tx.Exec(ctx, `DELETE FROM video_topics WHERE video_id = $1`, videoID); err != nil {
			return err
		}
		for t, w := range a.Topics {
			if _, err := tx.Exec(ctx, `INSERT INTO video_topics (video_id, topic_id, weight) VALUES ($1, $2, $3)`, videoID, t, w); err != nil {
				return err
			}
		}
	}
	if len(a.Tags) > 0 {
		if _, err := tx.Exec(ctx, `DELETE FROM video_tags WHERE video_id = $1`, videoID); err != nil {
			return err
		}
		for slug, w := range a.Tags {
			var tagID int
			if err := tx.QueryRow(ctx, `
				INSERT INTO tags (slug, name) VALUES ($1, $2)
				ON CONFLICT (slug) DO UPDATE SET slug = EXCLUDED.slug RETURNING id`, slug, slug).Scan(&tagID); err != nil {
				return err
			}
			if _, err := tx.Exec(ctx, `INSERT INTO video_tags (video_id, tag_id, weight) VALUES ($1, $2, $3) ON CONFLICT DO NOTHING`,
				videoID, tagID, w); err != nil {
				return err
			}
		}
	}
	return nil
}

// VideoForPipeline is the subset of video+channel data the pipeline needs.
type VideoForPipeline struct {
	ID             string
	Title          string
	Description    string
	ChannelID      string
	ChannelTitle   string
	DurationSec    int
	DefaultTopicID *int16
}

// GetVideoForPipeline loads a video with its channel title.
func (s *Store) GetVideoForPipeline(ctx context.Context, id string) (VideoForPipeline, error) {
	var v VideoForPipeline
	err := s.Pool.QueryRow(ctx, `
		SELECT v.id, v.title, v.description, v.channel_id, c.title, v.duration_sec, c.default_topic_id
		FROM videos v JOIN channels c ON c.id = v.channel_id WHERE v.id = $1`, id).Scan(
		&v.ID, &v.Title, &v.Description, &v.ChannelID, &v.ChannelTitle, &v.DurationSec, &v.DefaultTopicID)
	return v, notFound(err)
}

// VideoIDsByStatus lists video ids in a status (oldest first), for sweeps and admin tooling.
func (s *Store) VideoIDsByStatus(ctx context.Context, status string, limit int) ([]string, error) {
	rows, err := s.Pool.Query(ctx, `SELECT id FROM videos WHERE status = $1 ORDER BY updated_at LIMIT $2`, status, limit)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowTo[string])
}

// StuckProcessing returns videos left in 'processing' longer than d (worker crashed).
func (s *Store) StuckProcessing(ctx context.Context, d time.Duration) ([]string, error) {
	rows, err := s.Pool.Query(ctx, `SELECT id FROM videos WHERE status IN ('processing', 'transcribed') AND updated_at < now() - $1::interval`,
		fmt.Sprintf("%d seconds", int(d.Seconds())))
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowTo[string])
}

// RefreshPopularity recomputes the normalised popularity of ready videos from YouTube views
// (log-scaled, relative to the catalog), used until the app has its own engagement data.
func (s *Store) RefreshPopularity(ctx context.Context) error {
	_, err := s.Pool.Exec(ctx, `
		WITH m AS (SELECT max(ln(1 + view_count)) AS mx FROM videos WHERE status = 'ready')
		UPDATE videos v SET popularity = CASE WHEN m.mx > 0 THEN ln(1 + v.view_count) / m.mx ELSE 0 END
		FROM m WHERE v.status = 'ready'`)
	return err
}

// UserID is a helper type for nullable user references in queries.
type UserID = uuid.UUID

// StatusCount is the number of videos in one pipeline status.
type StatusCount struct {
	Status string
	Count  int64
}

// VideoStatusCounts summarises the pipeline (stctl status, ops dashboards).
func (s *Store) VideoStatusCounts(ctx context.Context) ([]StatusCount, error) {
	rows, err := s.Pool.Query(ctx, `SELECT status, count(*) FROM videos GROUP BY status ORDER BY status`)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowToStructByPos[StatusCount])
}

// ChannelExists reports whether a channel is in the catalog.
func (s *Store) ChannelExists(ctx context.Context, id string) (bool, error) {
	var ok bool
	err := s.Pool.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM channels WHERE id = $1)`, id).Scan(&ok)
	return ok, err
}
