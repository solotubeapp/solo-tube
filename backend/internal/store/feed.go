package store

import (
	"context"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/pgvector/pgvector-go"
)

// ChannelRef is the channel summary shown on cards.
type ChannelRef struct {
	ID           string `json:"id"`
	Title        string `json:"title"`
	ThumbnailURL string `json:"thumbnail_url"`
}

// VideoCard is a video as shown in feeds and lists.
type VideoCard struct {
	ID           string     `json:"id"`
	Title        string     `json:"title"`
	ThumbnailURL string     `json:"thumbnail_url"`
	DurationSec  int        `json:"duration_sec"`
	PublishedAt  time.Time  `json:"published_at"`
	Level        float32    `json:"level"`
	CEFR         string     `json:"cefr"`
	TopicIDs     []int16    `json:"topic_ids"`
	Channel      ChannelRef `json:"channel"`
	// Progress for the calling user (0 when never watched).
	PositionSec float32 `json:"position_sec"`
	Completed   bool    `json:"completed"`
}

const cardColumns = `
	v.id, v.title, v.thumbnail_url, v.duration_sec, v.published_at, COALESCE(v.level, 5), COALESCE(v.cefr, ''),
	COALESCE((SELECT array_agg(topic_id ORDER BY weight DESC) FROM video_topics WHERE video_id = v.id), '{}'),
	c.id, c.title, c.thumbnail_url,
	COALESCE(wp.position_sec, 0), COALESCE(wp.completed, false)`

func scanCard(row pgx.CollectableRow) (VideoCard, error) {
	var c VideoCard
	err := row.Scan(&c.ID, &c.Title, &c.ThumbnailURL, &c.DurationSec, &c.PublishedAt, &c.Level, &c.CEFR, &c.TopicIDs,
		&c.Channel.ID, &c.Channel.Title, &c.Channel.ThumbnailURL, &c.PositionSec, &c.Completed)
	return c, err
}

// Candidate is a ranking candidate with the raw features the scorer needs.
type Candidate struct {
	VideoID     string
	ChannelID   string
	Level       float32
	Popularity  float32
	PublishedAt time.Time
	TopicScore  float32 // sum over topics of video weight x user weight
	Similarity  float32 // cosine similarity to the user's interest vector, 0 when unknown
	Followed    bool
	Source      string
}

// ForYouCandidates returns up to limit ready videos near the user's level, excluding
// completed, hidden and blocked ones, with the features used by the scorer.
// Candidate sources (plan "Thuật toán feed"): topic match at level, followed channels,
// nearest by interest vector, plus a slice of exploration.
func (s *Store) ForYouCandidates(ctx context.Context, user uuid.UUID, level, band float32, limit int) ([]Candidate, error) {
	// Each source is a small index-backed scan; features are computed only for the
	// union, so the cost does not grow with the size of the catalog.
	rows, err := s.Pool.Query(ctx, `
		WITH ut AS (SELECT topic_id, weight FROM user_topics WHERE user_id = $1),
		     me AS (SELECT interest FROM users WHERE id = $1),
		     blocked AS (
		         SELECT v2.channel_id FROM video_feedback f JOIN videos v2 ON v2.id = f.video_id
		         WHERE f.user_id = $1 AND f.type = 'block_channel'),
		     excluded AS (
		         SELECT video_id FROM watch_progress WHERE user_id = $1 AND completed
		         UNION SELECT video_id FROM video_feedback WHERE user_id = $1 AND type = 'not_interested'),
		     pool AS (
		         -- topic match: the strongest videos of each of the user's topics
		         SELECT t.video_id AS id FROM ut, LATERAL (
		             SELECT vt.video_id FROM video_topics vt JOIN videos v ON v.id = vt.video_id
		             WHERE vt.topic_id = ut.topic_id AND v.status = 'ready'
		               AND v.level BETWEEN $2::real - $4::real AND $2::real + $4::real
		             ORDER BY vt.weight DESC, v.ready_at DESC LIMIT $3 / 4) t
		         UNION
		         -- nearest to the interest vector (HNSW)
		         (SELECT v.id FROM videos v, me
		          WHERE me.interest IS NOT NULL AND v.status = 'ready' AND v.embedding IS NOT NULL
		          ORDER BY v.embedding <=> me.interest LIMIT $3 / 2)
		         UNION
		         -- followed channels, newest first
		         (SELECT v.id FROM follows f JOIN videos v ON v.channel_id = f.channel_id AND v.status = 'ready'
		          WHERE f.user_id = $1 ORDER BY v.published_at DESC LIMIT $3 / 3)
		         UNION
		         -- trending in the app
		         (SELECT t.video_id FROM trending_scores t ORDER BY t.score DESC LIMIT $3 / 3)
		         UNION
		         -- fresh catalog (also the cold start when nothing else matches)
		         (SELECT v.id FROM videos v WHERE v.status = 'ready'
		            AND v.level BETWEEN $2::real - $4::real AND $2::real + $4::real
		          ORDER BY v.ready_at DESC LIMIT $3 / 2))
		SELECT v.id, v.channel_id, COALESCE(v.level, 5), v.popularity, v.published_at,
		       COALESCE((SELECT sum(vt.weight * ut.weight) FROM video_topics vt JOIN ut USING (topic_id) WHERE vt.video_id = v.id), 0)::real,
		       COALESCE((SELECT 1 - (v.embedding <=> me.interest) FROM me WHERE me.interest IS NOT NULL AND v.embedding IS NOT NULL), 0)::real,
		       EXISTS (SELECT 1 FROM follows f WHERE f.user_id = $1 AND f.channel_id = v.channel_id)
		FROM pool JOIN videos v ON v.id = pool.id
		WHERE v.status = 'ready'
		  AND v.level BETWEEN $2::real - $4::real AND $2::real + $4::real
		  AND v.id NOT IN (SELECT video_id FROM excluded)
		  AND v.channel_id NOT IN (SELECT channel_id FROM blocked)`, user, level, limit, band)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (Candidate, error) {
		var c Candidate
		err := r.Scan(&c.VideoID, &c.ChannelID, &c.Level, &c.Popularity, &c.PublishedAt, &c.TopicScore, &c.Similarity, &c.Followed)
		c.Source = "catalog"
		return c, err
	})
}

// CardsByIDs loads cards for the given ids, preserving the order of ids.
func (s *Store) CardsByIDs(ctx context.Context, user uuid.UUID, ids []string) ([]VideoCard, error) {
	if len(ids) == 0 {
		return []VideoCard{}, nil
	}
	rows, err := s.Pool.Query(ctx, `
		SELECT `+cardColumns+`
		FROM unnest($2::text[]) WITH ORDINALITY AS x(id, ord)
		JOIN videos v ON v.id = x.id AND v.status = 'ready'
		JOIN channels c ON c.id = v.channel_id
		LEFT JOIN watch_progress wp ON wp.user_id = $1 AND wp.video_id = v.id
		ORDER BY x.ord`, user, ids)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, scanCard)
}

// FollowingFeed lists new videos from followed channels, newest first (keyset pagination on
// published_at, id). before is the cursor; zero time means the first page.
func (s *Store) FollowingFeed(ctx context.Context, user uuid.UUID, beforeTS time.Time, beforeID string, limit int) ([]VideoCard, error) {
	if beforeTS.IsZero() {
		beforeTS = time.Now().Add(24 * time.Hour)
	}
	rows, err := s.Pool.Query(ctx, `
		SELECT `+cardColumns+`
		FROM follows f
		JOIN videos v ON v.channel_id = f.channel_id AND v.status = 'ready'
		JOIN channels c ON c.id = v.channel_id
		LEFT JOIN watch_progress wp ON wp.user_id = $1 AND wp.video_id = v.id
		WHERE f.user_id = $1 AND (v.published_at, v.id) < ($2, $3)
		ORDER BY v.published_at DESC, v.id DESC
		LIMIT $4`, user, beforeTS, beforeID, limit)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, scanCard)
}

// TrendingIDs returns ready video ids ranked by in-app trending score, falling back to
// recent popular videos while the app has little traffic. Filtered to the user's level band.
func (s *Store) TrendingIDs(ctx context.Context, user uuid.UUID, level, band float32, limit int) ([]string, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT v.id FROM videos v
		LEFT JOIN trending_scores t ON t.video_id = v.id
		WHERE v.status = 'ready' AND v.level BETWEEN $2::real - $4::real AND $2::real + $4::real
		  AND NOT EXISTS (SELECT 1 FROM video_feedback f WHERE f.user_id = $1 AND f.video_id = v.id AND f.type = 'not_interested')
		ORDER BY COALESCE(t.score, 0) DESC,
		         v.popularity * exp(-extract(epoch FROM now() - v.published_at) / (86400 * 30.0)) DESC
		LIMIT $3`, user, level, limit, band)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowTo[string])
}

// RecomputeTrending scores videos from the last 48 hours of in-app behaviour
// (plan: completes, saves and lookups, decayed by age in the app).
func (s *Store) RecomputeTrending(ctx context.Context) error {
	return s.Tx(ctx, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, `
			CREATE TEMP TABLE tmp_trend ON COMMIT DROP AS
			SELECT e.video_id,
			       (count(DISTINCT e.user_id) FILTER (WHERE e.event_type = 'video_end') * 3
			        + count(DISTINCT e.user_id) FILTER (WHERE e.event_type = 'word_lookup') * 2
			        + count(DISTINCT e.user_id) FILTER (WHERE e.event_type IN ('save_word', 'save_video')) * 2
			        + count(DISTINCT COALESCE(e.user_id::text, e.anon_id)) FILTER (WHERE e.event_type = 'play_start'))
			       / power(extract(epoch FROM now() - min(v.ready_at)) / 3600 + 2, 1.5) AS score
			FROM events e JOIN videos v ON v.id = e.video_id AND v.status = 'ready'
			WHERE e.server_ts > now() - interval '48 hours' AND e.video_id IS NOT NULL
			GROUP BY e.video_id`); err != nil {
			return err
		}
		if _, err := tx.Exec(ctx, `DELETE FROM trending_scores`); err != nil {
			return err
		}
		_, err := tx.Exec(ctx, `INSERT INTO trending_scores (video_id, score) SELECT video_id, score FROM tmp_trend WHERE score > 0`)
		return err
	})
}

// VideoDetail is the player screen payload.
type VideoDetail struct {
	VideoCard
	Description string     `json:"description"`
	ViewCount   int64      `json:"view_count"`
	Following   bool       `json:"following"`
	Languages   []string   `json:"subtitle_languages"`
	CueCount    int        `json:"cue_count"`
	ReadyAt     *time.Time `json:"ready_at"`
}

// GetVideoDetail loads one ready video for the caller.
func (s *Store) GetVideoDetail(ctx context.Context, user uuid.UUID, id string) (VideoDetail, error) {
	var d VideoDetail
	err := s.Pool.QueryRow(ctx, `
		SELECT `+cardColumns+`, v.description, v.view_count,
		       EXISTS (SELECT 1 FROM follows f WHERE f.user_id = $1 AND f.channel_id = v.channel_id),
		       COALESCE((SELECT array_agg(lang ORDER BY lang) FROM subtitle_tracks st WHERE st.video_id = v.id AND st.status = 'published'), '{}'),
		       COALESCE((SELECT cue_count FROM subtitle_tracks st WHERE st.video_id = v.id AND st.lang = 'en'), 0),
		       v.ready_at
		FROM videos v JOIN channels c ON c.id = v.channel_id
		LEFT JOIN watch_progress wp ON wp.user_id = $1 AND wp.video_id = v.id
		WHERE v.id = $2 AND v.status = 'ready'`, user, id).Scan(
		&d.ID, &d.Title, &d.ThumbnailURL, &d.DurationSec, &d.PublishedAt, &d.Level, &d.CEFR, &d.TopicIDs,
		&d.Channel.ID, &d.Channel.Title, &d.Channel.ThumbnailURL, &d.PositionSec, &d.Completed,
		&d.Description, &d.ViewCount, &d.Following, &d.Languages, &d.CueCount, &d.ReadyAt)
	return d, notFound(err)
}

// RelatedIDs returns the nearest ready videos by content vector, within ±1 level of the user,
// excluding the source video and completed ones (plan "Video tương tự").
func (s *Store) RelatedIDs(ctx context.Context, user uuid.UUID, videoID string, level float32, limit int) ([]string, error) {
	rows, err := s.Pool.Query(ctx, `
		WITH src AS (SELECT embedding, channel_id FROM videos WHERE id = $2)
		SELECT v.id FROM videos v, src
		WHERE v.status = 'ready' AND v.id <> $2 AND src.embedding IS NOT NULL AND v.embedding IS NOT NULL
		  AND v.level BETWEEN $3 - 1.0 AND $3 + 1.0
		  AND NOT EXISTS (SELECT 1 FROM watch_progress w WHERE w.user_id = $1 AND w.video_id = v.id AND w.completed)
		ORDER BY (v.embedding <=> src.embedding) - CASE WHEN v.channel_id = src.channel_id THEN 0.03 ELSE 0 END
		LIMIT $4`, user, videoID, level, limit)
	if err != nil {
		return nil, err
	}
	ids, err := pgx.CollectRows(rows, pgx.RowTo[string])
	if err != nil {
		return nil, err
	}
	if len(ids) >= limit/2 {
		return ids, nil
	}
	// Not enough embedded neighbours yet: fill with same-topic videos at the user's level.
	rows, err = s.Pool.Query(ctx, `
		SELECT v.id FROM videos v
		WHERE v.status = 'ready' AND v.id <> $1 AND NOT (v.id = ANY($4::text[]))
		  AND v.level BETWEEN $2 - 1.5 AND $2 + 1.5
		ORDER BY (SELECT COALESCE(sum(a.weight * b.weight), 0) FROM video_topics a JOIN video_topics b
		          ON a.topic_id = b.topic_id AND b.video_id = $1 WHERE a.video_id = v.id) DESC, v.popularity DESC
		LIMIT $3`, videoID, level, limit-len(ids), ids)
	if err != nil {
		return nil, err
	}
	more, err := pgx.CollectRows(rows, pgx.RowTo[string])
	return append(ids, more...), err
}

// SaveProgress upserts the watch position. watchedDelta is added to total watched time.
func (s *Store) SaveProgress(ctx context.Context, user uuid.UUID, videoID string, pos, watchedDelta float32, completed bool) error {
	_, err := s.Pool.Exec(ctx, `
		INSERT INTO watch_progress (user_id, video_id, position_sec, watched_sec, completed)
		VALUES ($1, $2, $3, $4, $5)
		ON CONFLICT (user_id, video_id) DO UPDATE SET position_sec = EXCLUDED.position_sec,
			watched_sec = watch_progress.watched_sec + EXCLUDED.watched_sec,
			completed = watch_progress.completed OR EXCLUDED.completed, updated_at = now()`,
		user, videoID, pos, watchedDelta, completed)
	return err
}

// ContinueWatching returns the most recent unfinished video, if any.
func (s *Store) ContinueWatching(ctx context.Context, user uuid.UUID) (*VideoCard, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT `+cardColumns+`
		FROM watch_progress wp
		JOIN videos v ON v.id = wp.video_id AND v.status = 'ready'
		JOIN channels c ON c.id = v.channel_id
		WHERE wp.user_id = $1 AND NOT wp.completed AND wp.position_sec > 15
		  AND wp.updated_at > now() - interval '14 days'
		ORDER BY wp.updated_at DESC LIMIT 1`, user)
	if err != nil {
		return nil, err
	}
	cards, err := pgx.CollectRows(rows, scanCard)
	if err != nil || len(cards) == 0 {
		return nil, err
	}
	return &cards[0], nil
}

// Follow adds a follow. Returns ErrNotFound for an unknown channel.
func (s *Store) Follow(ctx context.Context, user uuid.UUID, channelID string) error {
	_, err := s.Pool.Exec(ctx, `INSERT INTO follows (user_id, channel_id) VALUES ($1, $2) ON CONFLICT DO NOTHING`, user, channelID)
	if IsForeignKeyViolation(err) {
		return ErrNotFound
	}
	return err
}

// Unfollow removes a follow.
func (s *Store) Unfollow(ctx context.Context, user uuid.UUID, channelID string) error {
	_, err := s.Pool.Exec(ctx, `DELETE FROM follows WHERE user_id = $1 AND channel_id = $2`, user, channelID)
	return err
}

// AddFeedback records like / not interested / block / too hard / too easy.
func (s *Store) AddFeedback(ctx context.Context, user uuid.UUID, videoID, typ string) error {
	_, err := s.Pool.Exec(ctx, `INSERT INTO video_feedback (user_id, video_id, type) VALUES ($1, $2, $3) ON CONFLICT DO NOTHING`,
		user, videoID, typ)
	if IsForeignKeyViolation(err) {
		return ErrNotFound
	}
	return err
}

// UpdateInterest moves the user's interest vector toward a watched video's embedding
// (exponential moving average; weight grows with the share watched).
func (s *Store) UpdateInterest(ctx context.Context, user uuid.UUID, videoID string, weight float32) error {
	var emb *pgvector.Vector
	if err := s.Pool.QueryRow(ctx, `SELECT embedding FROM videos WHERE id = $1`, videoID).Scan(&emb); err != nil || emb == nil {
		return notFound(err)
	}
	var cur *pgvector.Vector
	if err := s.Pool.QueryRow(ctx, `SELECT interest FROM users WHERE id = $1`, user).Scan(&cur); err != nil {
		return notFound(err)
	}
	v := emb.Slice()
	if cur != nil {
		c := cur.Slice()
		a := min(max(weight, 0.02), 0.5)
		for i := range v {
			v[i] = c[i]*(1-a) + v[i]*a
		}
	}
	_, err := s.Pool.Exec(ctx, `UPDATE users SET interest = $2 WHERE id = $1`, user, pgvector.NewVector(v))
	return err
}

// SaveRecRequest logs one served feed (needed to train ranking models later).
func (s *Store) SaveRecRequest(ctx context.Context, id uuid.UUID, user uuid.UUID, surface, model string, items []byte) error {
	_, err := s.Pool.Exec(ctx, `INSERT INTO rec_requests (request_id, user_id, surface, model_version, items) VALUES ($1, $2, $3, $4, $5)`,
		id, user, surface, model, items)
	return err
}
