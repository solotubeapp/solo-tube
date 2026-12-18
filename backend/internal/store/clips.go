package store

import (
	"context"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"github.com/solotubeapp/solo-tube/backend/internal/ids"
)

// ClipDraft is one clip picked by the pipeline, already validated (cue-aligned,
// 20-60 s, no overlap).
type ClipDraft struct {
	StartSec float32
	EndSec   float32
	FirstCue int // cue ids, inclusive
	LastCue  int
	Title    string
	Quality  float32 // 0..1
}

// ReplaceClips stores the clips picked for a video in one transaction. A clip with
// the same range keeps its id (so saves survive a re-run); clips the new run did not
// pick are hidden, not deleted, because learners may have saved them.
func (s *Store) ReplaceClips(ctx context.Context, videoID string, drafts []ClipDraft, modelVersion string) ([]uuid.UUID, error) {
	kept := make([]uuid.UUID, 0, len(drafts))
	err := s.Tx(ctx, func(tx pgx.Tx) error {
		kept = kept[:0]
		for _, d := range drafts {
			var id uuid.UUID
			if err := tx.QueryRow(ctx, `
				INSERT INTO clips (id, video_id, start_sec, end_sec, first_cue, last_cue, title, level, quality, model_version)
				SELECT $1, $2, $3, $4, $5, $6, $7, v.level, $8, $9 FROM videos v WHERE v.id = $2
				ON CONFLICT (video_id, start_sec, end_sec) DO UPDATE SET
					first_cue = EXCLUDED.first_cue, last_cue = EXCLUDED.last_cue, title = EXCLUDED.title,
					level = EXCLUDED.level, quality = EXCLUDED.quality, model_version = EXCLUDED.model_version,
					status = 'active', updated_at = now()
				RETURNING id`,
				ids.New(), videoID, d.StartSec, d.EndSec, d.FirstCue, d.LastCue, d.Title, d.Quality, modelVersion).Scan(&id); err != nil {
				return notFound(err)
			}
			kept = append(kept, id)
		}
		_, err := tx.Exec(ctx, `
			UPDATE clips SET status = 'hidden', updated_at = now()
			WHERE video_id = $1 AND status = 'active' AND NOT (id = ANY($2::uuid[]))`, videoID, kept)
		return err
	})
	return kept, err
}

// ClipCard is a clip as shown in the Clips tab: its range in the video, the video
// card (channel, level, thumbnail) and the caller's follow/save state.
type ClipCard struct {
	ID        uuid.UUID  `json:"id"`
	VideoID   string     `json:"video_id"`
	StartSec  float32    `json:"start_sec"`
	EndSec    float32    `json:"end_sec"`
	FirstCue  int        `json:"first_cue"`
	LastCue   int        `json:"last_cue"`
	Title     string     `json:"title"`
	Level     float32    `json:"level"`
	CEFR      string     `json:"cefr"`
	Quality   float32    `json:"quality"`
	CreatedAt time.Time  `json:"created_at"`
	Video     VideoCard  `json:"video"`
	Following bool       `json:"following"`
	Saved     bool       `json:"saved"`
	SavedAt   *time.Time `json:"saved_at,omitempty"`
}

// clipColumns needs aliases k (clips), v (videos), c (channels), wp (watch_progress of
// $1) and $1 = the calling user.
const clipColumns = `
	k.id, k.video_id, k.start_sec, k.end_sec, k.first_cue, k.last_cue, k.title,
	COALESCE(k.level, v.level, 5), COALESCE(v.cefr, ''), k.quality, k.created_at,
	` + cardColumns + `,
	EXISTS (SELECT 1 FROM follows f WHERE f.user_id = $1 AND f.channel_id = v.channel_id),
	EXISTS (SELECT 1 FROM saved_clips sc WHERE sc.user_id = $1 AND sc.clip_id = k.id)`

func scanClip(row pgx.CollectableRow) (ClipCard, error) {
	var k ClipCard
	c := &k.Video
	err := row.Scan(&k.ID, &k.VideoID, &k.StartSec, &k.EndSec, &k.FirstCue, &k.LastCue, &k.Title, &k.Level, &k.CEFR, &k.Quality, &k.CreatedAt,
		&c.ID, &c.Title, &c.ThumbnailURL, &c.DurationSec, &c.PublishedAt, &c.Level, &c.CEFR, &c.TopicIDs,
		&c.Channel.ID, &c.Channel.Title, &c.Channel.ThumbnailURL, &c.PositionSec, &c.Completed,
		&k.Following, &k.Saved)
	return k, err
}

// ClipCardsByIDs loads active clips of ready videos, preserving the order of ids.
func (s *Store) ClipCardsByIDs(ctx context.Context, user uuid.UUID, clipIDs []uuid.UUID) ([]ClipCard, error) {
	if len(clipIDs) == 0 {
		return []ClipCard{}, nil
	}
	rows, err := s.Pool.Query(ctx, `
		SELECT `+clipColumns+`
		FROM unnest($2::uuid[]) WITH ORDINALITY AS x(id, ord)
		JOIN clips k ON k.id = x.id AND k.status = 'active'
		JOIN videos v ON v.id = k.video_id AND v.status = 'ready'
		JOIN channels c ON c.id = v.channel_id
		LEFT JOIN watch_progress wp ON wp.user_id = $1 AND wp.video_id = v.id
		ORDER BY x.ord`, user, clipIDs)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, scanClip)
}

// ClipsForVideo lists a ready video's active clips in playback order.
func (s *Store) ClipsForVideo(ctx context.Context, user uuid.UUID, videoID string) ([]ClipCard, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT `+clipColumns+`
		FROM clips k
		JOIN videos v ON v.id = k.video_id AND v.status = 'ready'
		JOIN channels c ON c.id = v.channel_id
		LEFT JOIN watch_progress wp ON wp.user_id = $1 AND wp.video_id = v.id
		WHERE k.video_id = $2 AND k.status = 'active'
		ORDER BY k.start_sec`, user, videoID)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, scanClip)
}

// ClipCandidate is a clip ranking candidate with the raw features the scorer needs.
type ClipCandidate struct {
	ClipID      uuid.UUID
	VideoID     string
	ChannelID   string
	Level       float32
	Quality     float32
	Popularity  float32 // clip engagement blended with the video's popularity
	PublishedAt time.Time
	TopicScore  float32
	Followed    bool
	Seen        bool // viewed by this user in the last seenWindow
}

// ClipCandidates returns up to limit active clips of ready videos near the learner's
// level, from a few index-backed sources (topic match, followed channels, popular,
// fresh), excluding blocked channels and "not interested" videos. Clips the learner
// viewed recently are kept but flagged, so the ranker can push them to the end
// instead of leaving a small catalog empty.
func (s *Store) ClipCandidates(ctx context.Context, user uuid.UUID, level, band float32, limit int) ([]ClipCandidate, error) {
	rows, err := s.Pool.Query(ctx, `
		WITH ut AS (SELECT topic_id, weight FROM user_topics WHERE user_id = $1),
		     blocked AS (
		         SELECT v2.channel_id FROM video_feedback f JOIN videos v2 ON v2.id = f.video_id
		         WHERE f.user_id = $1 AND f.type = 'block_channel'),
		     excluded AS (SELECT video_id FROM video_feedback WHERE user_id = $1 AND type = 'not_interested'),
		     seen AS (
		         SELECT DISTINCT e.props->>'clip_id' AS id FROM events e
		         WHERE e.user_id = $1 AND e.event_type = 'clip_view' AND e.server_ts > now() - interval '7 days'),
		     pool AS (
		         -- topic match: the best clips of each of the learner's topics
		         SELECT t.id FROM ut, LATERAL (
		             SELECT k.id FROM video_topics vt
		             JOIN videos v ON v.id = vt.video_id AND v.status = 'ready'
		             JOIN clips k ON k.video_id = v.id AND k.status = 'active'
		             WHERE vt.topic_id = ut.topic_id
		               AND k.level BETWEEN $2::real - $4::real AND $2::real + $4::real
		             ORDER BY vt.weight DESC, k.quality + k.popularity DESC LIMIT $3 / 4) t
		         UNION
		         -- followed channels, newest videos first
		         (SELECT k.id FROM follows f
		          JOIN videos v ON v.channel_id = f.channel_id AND v.status = 'ready'
		          JOIN clips k ON k.video_id = v.id AND k.status = 'active'
		          WHERE f.user_id = $1 ORDER BY v.published_at DESC LIMIT $3 / 3)
		         UNION
		         -- what other learners finish, replay and save
		         (SELECT k.id FROM clips k WHERE k.status = 'active'
		            AND k.level BETWEEN $2::real - $4::real AND $2::real + $4::real
		          ORDER BY k.popularity DESC LIMIT $3 / 3)
		         UNION
		         -- fresh clips (also the cold start)
		         (SELECT k.id FROM clips k WHERE k.status = 'active'
		            AND k.level BETWEEN $2::real - $4::real AND $2::real + $4::real
		          ORDER BY k.created_at DESC LIMIT $3 / 2))
		SELECT k.id, k.video_id, v.channel_id, COALESCE(k.level, v.level, 5), k.quality,
		       (0.6 * k.popularity + 0.4 * v.popularity)::real, v.published_at,
		       COALESCE((SELECT sum(vt.weight * ut.weight) FROM video_topics vt JOIN ut USING (topic_id) WHERE vt.video_id = v.id), 0)::real,
		       EXISTS (SELECT 1 FROM follows f WHERE f.user_id = $1 AND f.channel_id = v.channel_id),
		       k.id::text IN (SELECT id FROM seen WHERE id IS NOT NULL)
		FROM pool JOIN clips k ON k.id = pool.id
		JOIN videos v ON v.id = k.video_id
		WHERE v.status = 'ready' AND k.status = 'active'
		  AND COALESCE(k.level, v.level, 5) BETWEEN $2::real - $4::real AND $2::real + $4::real
		  AND v.id NOT IN (SELECT video_id FROM excluded)
		  AND v.channel_id NOT IN (SELECT channel_id FROM blocked)`, user, level, limit, band)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (ClipCandidate, error) {
		var c ClipCandidate
		err := r.Scan(&c.ClipID, &c.VideoID, &c.ChannelID, &c.Level, &c.Quality, &c.Popularity, &c.PublishedAt, &c.TopicScore, &c.Followed, &c.Seen)
		return c, err
	})
}

// ClipKey is a keyset position in the Following clip list: newest video first, and
// within a video its clips in playback order.
type ClipKey struct {
	PublishedAt time.Time
	VideoID     string
	StartSec    float32
}

// FollowingClips lists clips from followed channels after the key (a zero key is the
// first page): newest video first, each video's clips in playback order.
func (s *Store) FollowingClips(ctx context.Context, user uuid.UUID, after ClipKey, limit int) ([]ClipCard, error) {
	if after.PublishedAt.IsZero() {
		after = ClipKey{PublishedAt: time.Now().Add(24 * time.Hour)}
	}
	rows, err := s.Pool.Query(ctx, `
		SELECT `+clipColumns+`
		FROM follows f
		JOIN videos v ON v.channel_id = f.channel_id AND v.status = 'ready'
		JOIN clips k ON k.video_id = v.id AND k.status = 'active'
		JOIN channels c ON c.id = v.channel_id
		LEFT JOIN watch_progress wp ON wp.user_id = $1 AND wp.video_id = v.id
		WHERE f.user_id = $1
		  AND ((v.published_at, v.id) < ($2, $3)
		       OR (v.published_at = $2 AND v.id = $3 AND k.start_sec > $4::real))
		ORDER BY v.published_at DESC, v.id DESC, k.start_sec
		LIMIT $5`, user, after.PublishedAt, after.VideoID, after.StartSec, limit)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, scanClip)
}

// SaveClip adds a clip to the learner's saved list (idempotent). ErrNotFound for an
// unknown clip.
func (s *Store) SaveClip(ctx context.Context, user, clipID uuid.UUID) error {
	_, err := s.Pool.Exec(ctx, `INSERT INTO saved_clips (user_id, clip_id) VALUES ($1, $2) ON CONFLICT DO NOTHING`, user, clipID)
	if IsForeignKeyViolation(err) {
		return ErrNotFound
	}
	return err
}

// UnsaveClip removes a clip from the saved list (idempotent).
func (s *Store) UnsaveClip(ctx context.Context, user, clipID uuid.UUID) error {
	_, err := s.Pool.Exec(ctx, `DELETE FROM saved_clips WHERE user_id = $1 AND clip_id = $2`, user, clipID)
	return err
}

// SavedClips lists saved clips, most recently saved first (keyset on saved time, clip
// id). Hidden clips stay listed: the learner saved that moment and the video still
// plays it. A zero beforeTS is the first page.
func (s *Store) SavedClips(ctx context.Context, user uuid.UUID, beforeTS time.Time, beforeID uuid.UUID, limit int) ([]ClipCard, error) {
	if beforeTS.IsZero() {
		beforeTS = time.Now().Add(24 * time.Hour)
		beforeID = uuid.Max
	}
	rows, err := s.Pool.Query(ctx, `
		SELECT `+clipColumns+`, sc.created_at
		FROM saved_clips sc
		JOIN clips k ON k.id = sc.clip_id
		JOIN videos v ON v.id = k.video_id AND v.status = 'ready'
		JOIN channels c ON c.id = v.channel_id
		LEFT JOIN watch_progress wp ON wp.user_id = $1 AND wp.video_id = v.id
		WHERE sc.user_id = $1 AND (sc.created_at, sc.clip_id) < ($2, $3)
		ORDER BY sc.created_at DESC, sc.clip_id DESC
		LIMIT $4`, user, beforeTS, beforeID, limit)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (ClipCard, error) {
		var k ClipCard
		var at time.Time
		c := &k.Video
		err := r.Scan(&k.ID, &k.VideoID, &k.StartSec, &k.EndSec, &k.FirstCue, &k.LastCue, &k.Title, &k.Level, &k.CEFR, &k.Quality, &k.CreatedAt,
			&c.ID, &c.Title, &c.ThumbnailURL, &c.DurationSec, &c.PublishedAt, &c.Level, &c.CEFR, &c.TopicIDs,
			&c.Channel.ID, &c.Channel.Title, &c.Channel.ThumbnailURL, &c.PositionSec, &c.Completed,
			&k.Following, &k.Saved, &at)
		k.SavedAt = &at
		return k, err
	})
}

// RecomputeClipPopularity scores clips from the last 14 days of clip events: share of
// distinct viewers who finished, replayed or saved it, minus quick skips, smoothed
// toward 0 so a handful of views can't put a clip on top. Runs with trending.
func (s *Store) RecomputeClipPopularity(ctx context.Context) error {
	return s.Tx(ctx, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, `
			CREATE TEMP TABLE tmp_clip_pop ON COMMIT DROP AS
			WITH ev AS (
				SELECT (e.props->>'clip_id')::uuid AS clip_id, e.event_type,
				       COALESCE(e.user_id::text, e.anon_id) AS who
				FROM events e
				WHERE e.server_ts > now() - interval '14 days'
				  AND e.event_type IN ('clip_view', 'clip_complete', 'clip_replay', 'clip_skip', 'clip_save')
				  AND e.props->>'clip_id' ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$')
			SELECT clip_id,
			       GREATEST(0, LEAST(1,
			         (count(DISTINCT who) FILTER (WHERE event_type = 'clip_complete')
			          + 0.5 * count(DISTINCT who) FILTER (WHERE event_type = 'clip_replay')
			          + 2 * count(DISTINCT who) FILTER (WHERE event_type = 'clip_save')
			          - count(DISTINCT who) FILTER (WHERE event_type = 'clip_skip'))
			         / (count(DISTINCT who) FILTER (WHERE event_type = 'clip_view') + 10.0))) AS score
			FROM ev GROUP BY clip_id`); err != nil {
			return err
		}
		if _, err := tx.Exec(ctx, `
			UPDATE clips k SET popularity = t.score FROM tmp_clip_pop t
			WHERE k.id = t.clip_id AND k.popularity IS DISTINCT FROM t.score::real`); err != nil {
			return err
		}
		_, err := tx.Exec(ctx, `
			UPDATE clips SET popularity = 0
			WHERE popularity <> 0 AND id NOT IN (SELECT clip_id FROM tmp_clip_pop)`)
		return err
	})
}

// ExportClip is an active clip with what a static snapshot needs to rank and play it
// on the device (web preview without a backend).
type ExportClip struct {
	ClipCard
	Popularity   float32           `json:"popularity"`
	TopicWeights map[int16]float32 `json:"topic_weights"`
}

// ExportClips lists every active clip of a ready video for a static snapshot.
func (s *Store) ExportClips(ctx context.Context) ([]ExportClip, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT `+clipColumns+`, (0.6 * k.popularity + 0.4 * v.popularity)::real,
		       COALESCE((SELECT jsonb_object_agg(topic_id, weight) FROM video_topics WHERE video_id = v.id), '{}')
		FROM clips k
		JOIN videos v ON v.id = k.video_id AND v.status = 'ready'
		JOIN channels c ON c.id = v.channel_id
		LEFT JOIN watch_progress wp ON false
		WHERE k.status = 'active'
		ORDER BY v.ready_at DESC, k.start_sec`, nil)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (ExportClip, error) {
		var e ExportClip
		k := &e.ClipCard
		c := &k.Video
		err := r.Scan(&k.ID, &k.VideoID, &k.StartSec, &k.EndSec, &k.FirstCue, &k.LastCue, &k.Title, &k.Level, &k.CEFR, &k.Quality, &k.CreatedAt,
			&c.ID, &c.Title, &c.ThumbnailURL, &c.DurationSec, &c.PublishedAt, &c.Level, &c.CEFR, &c.TopicIDs,
			&c.Channel.ID, &c.Channel.Title, &c.Channel.ThumbnailURL, &c.PositionSec, &c.Completed,
			&k.Following, &k.Saved, &e.Popularity, &e.TopicWeights)
		return e, err
	})
}
