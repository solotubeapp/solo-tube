package store

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"github.com/solotubeapp/solo-tube/backend/internal/vocab"
)

// ---------------------------------------------------------------- Profile (wave 2, QA #10)

// ListedVideo is a video in a learner's own list (saved or history) with the time it
// was added or last watched: the list's sort key.
type ListedVideo struct {
	VideoCard
	At time.Time `json:"at"`
}

func scanListed(row pgx.CollectableRow) (ListedVideo, error) {
	var l ListedVideo
	c := &l.VideoCard
	err := row.Scan(&c.ID, &c.Title, &c.ThumbnailURL, &c.DurationSec, &c.PublishedAt, &c.Level, &c.CEFR, &c.TopicIDs,
		&c.Channel.ID, &c.Channel.Title, &c.Channel.ThumbnailURL, &c.PositionSec, &c.Completed, &l.At)
	return l, err
}

// SaveVideo adds a video to the learner's "Save for later" list (idempotent: saving
// again keeps the first time). ErrNotFound for an unknown video.
func (s *Store) SaveVideo(ctx context.Context, user uuid.UUID, videoID string) error {
	_, err := s.Pool.Exec(ctx, `INSERT INTO saved_videos (user_id, video_id) VALUES ($1, $2) ON CONFLICT DO NOTHING`, user, videoID)
	if IsForeignKeyViolation(err) {
		return ErrNotFound
	}
	return err
}

// UnsaveVideo removes a video from the saved list (idempotent).
func (s *Store) UnsaveVideo(ctx context.Context, user uuid.UUID, videoID string) error {
	_, err := s.Pool.Exec(ctx, `DELETE FROM saved_videos WHERE user_id = $1 AND video_id = $2`, user, videoID)
	return err
}

// SavedVideos lists saved ready videos, most recently saved first, after the keyset
// position (beforeTS, beforeID); a zero beforeTS is the first page.
func (s *Store) SavedVideos(ctx context.Context, user uuid.UUID, beforeTS time.Time, beforeID string, limit int) ([]ListedVideo, error) {
	if beforeTS.IsZero() {
		beforeTS, beforeID = time.Now().Add(24*time.Hour), ""
	}
	rows, err := s.Pool.Query(ctx, `
		SELECT `+cardColumns+`, sv.saved_at
		FROM saved_videos sv
		JOIN videos v ON v.id = sv.video_id AND v.status = 'ready'
		JOIN channels c ON c.id = v.channel_id
		LEFT JOIN watch_progress wp ON wp.user_id = $1 AND wp.video_id = v.id
		WHERE sv.user_id = $1 AND (sv.saved_at < $2 OR (sv.saved_at = $2 AND sv.video_id < $3))
		ORDER BY sv.saved_at DESC, sv.video_id DESC
		LIMIT $4`, user, beforeTS, beforeID, limit)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, scanListed)
}

// SavedVideoCount counts the learner's saved ready videos (the Profile row badge).
func (s *Store) SavedVideoCount(ctx context.Context, user uuid.UUID) (int, error) {
	var n int
	err := s.Pool.QueryRow(ctx, `
		SELECT count(*) FROM saved_videos sv JOIN videos v ON v.id = sv.video_id AND v.status = 'ready'
		WHERE sv.user_id = $1`, user).Scan(&n)
	return n, err
}

// WatchHistory lists the videos the learner watched, most recent first, after the
// keyset position (beforeTS, beforeID); a zero beforeTS is the first page.
func (s *Store) WatchHistory(ctx context.Context, user uuid.UUID, beforeTS time.Time, beforeID string, limit int) ([]ListedVideo, error) {
	if beforeTS.IsZero() {
		beforeTS, beforeID = time.Now().Add(24*time.Hour), ""
	}
	rows, err := s.Pool.Query(ctx, `
		SELECT `+cardColumns+`, wp.updated_at
		FROM watch_progress wp
		JOIN videos v ON v.id = wp.video_id AND v.status = 'ready'
		JOIN channels c ON c.id = v.channel_id
		WHERE wp.user_id = $1 AND (wp.updated_at < $2 OR (wp.updated_at = $2 AND wp.video_id < $3))
		ORDER BY wp.updated_at DESC, wp.video_id DESC
		LIMIT $4`, user, beforeTS, beforeID, limit)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, scanListed)
}

// AddWatchTime adds seconds watched to the learner's local day (summed over devices).
func (s *Store) AddWatchTime(ctx context.Context, user uuid.UUID, day time.Time, sec float32) error {
	if sec <= 0 {
		return nil
	}
	_, err := s.Pool.Exec(ctx, `
		INSERT INTO watch_days (user_id, day, watch_sec) VALUES ($1, $2, $3)
		ON CONFLICT (user_id, day) DO UPDATE SET watch_sec = watch_days.watch_sec + EXCLUDED.watch_sec`,
		user, day, sec)
	return err
}

// WatchDay is the time watched on one learner-local day.
type WatchDay struct {
	Day      string `json:"day"` // YYYY-MM-DD
	WatchSec int    `json:"watch_sec"`
}

// WatchTime returns seconds watched per day from `from` to `to` (inclusive, oldest
// first, every day present). A day counts the larger of the cross-device sum of
// progress saves and the per-device streak totals, so days recorded before watch_days
// existed (or by an app that only reported streak activity) still show.
func (s *Store) WatchTime(ctx context.Context, user uuid.UUID, from, to time.Time) ([]WatchDay, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT to_char(d.day, 'YYYY-MM-DD'),
		       GREATEST(COALESCE(w.watch_sec, 0), COALESCE(a.watch_sec, 0))::int
		FROM generate_series($2::date, $3::date, interval '1 day') AS d(day)
		LEFT JOIN watch_days w ON w.user_id = $1 AND w.day = d.day::date
		LEFT JOIN activity_days a ON a.user_id = $1 AND a.day = d.day::date
		ORDER BY d.day`, user, from, to)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (WatchDay, error) {
		var d WatchDay
		err := r.Scan(&d.Day, &d.WatchSec)
		return d, err
	})
}

// ---------------------------------------------------------------- Channel page (wave 2, QA #10)

// ChannelClips lists a channel's active clips after the key (a zero key is the first
// page): newest video first, each video's clips in playback order.
func (s *Store) ChannelClips(ctx context.Context, user uuid.UUID, channelID string, after ClipKey, limit int) ([]ClipCard, error) {
	if after.PublishedAt.IsZero() {
		after = ClipKey{PublishedAt: time.Now().Add(24 * time.Hour)}
	}
	rows, err := s.Pool.Query(ctx, `
		SELECT `+clipColumns+`
		FROM videos v
		JOIN clips k ON k.video_id = v.id AND k.status = 'active'
		JOIN channels c ON c.id = v.channel_id
		LEFT JOIN watch_progress wp ON wp.user_id = $1 AND wp.video_id = v.id
		WHERE v.channel_id = $2 AND v.status = 'ready'
		  AND ((v.published_at, v.id) < ($3, $4)
		       OR (v.published_at = $3 AND v.id = $4 AND k.start_sec > $5::real))
		ORDER BY v.published_at DESC, v.id DESC, k.start_sec
		LIMIT $6`, user, channelID, after.PublishedAt, after.VideoID, after.StartSec, limit)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, scanClip)
}

// ChannelLearnerCount counts the learners who follow a channel.
func (s *Store) ChannelLearnerCount(ctx context.Context, channelID string) (int64, error) {
	var n int64
	err := s.Pool.QueryRow(ctx, `SELECT count(*) FROM follows WHERE channel_id = $1`, channelID).Scan(&n)
	return n, err
}

// Channel vocabulary settings.
const (
	// VocabSampleVideos bounds the work of one recompute: the channel's newest ready videos.
	VocabSampleVideos = 40
	// vocabStatsLimit is how many of the channel's most frequent words are ranked.
	vocabStatsLimit = 400
	// VocabMaxAge refreshes a cached list even without new videos, so catalog-wide
	// frequencies (lemma_df, nightly) reach it.
	VocabMaxAge = 7 * 24 * time.Hour
)

// ChannelVocab returns a channel's ranked candidate words (vocab.Rank), from the
// cache when it is fresh: computed after the channel's newest ready video and less than
// VocabMaxAge ago. Otherwise it recomputes from the precomputed per-video lemma counts
// of the newest VocabSampleVideos videos and stores the result. ErrNotFound for an
// unknown channel.
func (s *Store) ChannelVocab(ctx context.Context, channelID string) ([]vocab.Word, error) {
	var (
		cached     []byte
		cachedAt   *time.Time
		computedAt *time.Time
		newest     *time.Time
		exists     bool
	)
	err := s.Pool.QueryRow(ctx, `
		SELECT true,
		       (SELECT max(ready_at) FROM videos WHERE channel_id = c.id AND status = 'ready'),
		       cv.words, cv.newest_ready_at, cv.computed_at
		FROM channels c LEFT JOIN channel_vocab cv ON cv.channel_id = c.id
		WHERE c.id = $1`, channelID).Scan(&exists, &newest, &cached, &cachedAt, &computedAt)
	if err != nil {
		return nil, notFound(err)
	}
	fresh := cached != nil && computedAt != nil && time.Since(*computedAt) < VocabMaxAge &&
		(newest == nil || (cachedAt != nil && !newest.After(*cachedAt)))
	if fresh {
		var words []vocab.Word
		if err := json.Unmarshal(cached, &words); err == nil {
			return words, nil
		}
	}
	words, err := s.computeChannelVocab(ctx, channelID)
	if err != nil {
		return nil, err
	}
	raw, _ := json.Marshal(words)
	_, err = s.Pool.Exec(ctx, `
		INSERT INTO channel_vocab (channel_id, words, newest_ready_at, computed_at) VALUES ($1, $2, $3, now())
		ON CONFLICT (channel_id) DO UPDATE SET words = EXCLUDED.words, newest_ready_at = EXCLUDED.newest_ready_at,
			computed_at = EXCLUDED.computed_at`, channelID, raw, newest)
	return words, err
}

func (s *Store) computeChannelVocab(ctx context.Context, channelID string) ([]vocab.Word, error) {
	var sampled, catalog int
	if err := s.Pool.QueryRow(ctx, `
		SELECT (SELECT count(*) FROM (SELECT 1 FROM videos WHERE channel_id = $1 AND status = 'ready' LIMIT $2) x)::int,
		       (SELECT count(*) FROM videos WHERE status = 'ready')::int`, channelID, VocabSampleVideos).
		Scan(&sampled, &catalog); err != nil {
		return nil, err
	}
	if sampled == 0 {
		return []vocab.Word{}, nil
	}
	rows, err := s.Pool.Query(ctx, `
		WITH vids AS (
			SELECT id FROM videos WHERE channel_id = $1 AND status = 'ready'
			ORDER BY ready_at DESC NULLS LAST, id LIMIT $2),
		agg AS (
			SELECT vl.lemma, count(*)::int AS videos, sum(vl.n)::int AS hits
			FROM video_lemmas vl JOIN vids ON vids.id = vl.video_id
			WHERE NOT (vl.lemma = ANY($3::text[]))
			GROUP BY vl.lemma
			ORDER BY sum(vl.n) DESC, vl.lemma
			LIMIT $4)
		SELECT a.lemma, a.videos, a.hits, COALESCE(d.videos, 0)
		FROM agg a LEFT JOIN lemma_df d ON d.lemma = a.lemma`,
		channelID, VocabSampleVideos, vocab.BasicWords(), vocabStatsLimit)
	if err != nil {
		return nil, err
	}
	stats, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (vocab.Stat, error) {
		var st vocab.Stat
		err := r.Scan(&st.Lemma, &st.Videos, &st.Hits, &st.DF)
		return st, err
	})
	if err != nil {
		return nil, err
	}
	return vocab.Rank(stats, sampled, catalog), nil
}

// Meanings returns the dictionary meaning of each lemma that has an entry in lang.
func (s *Store) Meanings(ctx context.Context, lang string, lemmas []string) (map[string]string, error) {
	out := map[string]string{}
	if len(lemmas) == 0 {
		return out, nil
	}
	rows, err := s.Pool.Query(ctx, `SELECT lemma, meaning FROM dictionary_entries WHERE lang = $1 AND lemma = ANY($2)`, lang, lemmas)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var l, m string
		if err := rows.Scan(&l, &m); err != nil {
			return nil, err
		}
		out[l] = m
	}
	return out, rows.Err()
}

// RefreshLemmaDF recounts in how many videos each lemma occurs (nightly; also when the
// lemma backfill finishes). One pass over video_lemmas, swapped in one transaction.
func (s *Store) RefreshLemmaDF(ctx context.Context) error {
	return s.Tx(ctx, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, `DELETE FROM lemma_df`); err != nil {
			return err
		}
		_, err := tx.Exec(ctx, `
			INSERT INTO lemma_df (lemma, videos)
			SELECT vl.lemma, count(*)::int FROM video_lemmas vl
			JOIN videos v ON v.id = vl.video_id AND v.status = 'ready'
			GROUP BY vl.lemma`)
		return err
	})
}

// VideoLemmasBackfill is the maintenance job that counts the lemmas of videos that
// had subtitles before migration 00008 (a trigger covers every later track).
const VideoLemmasBackfill = "video_lemmas_backfill"

// BackfillVideoLemmas counts the lemmas of the next batch of videos (in id order) that
// have an English track but no counts yet, and moves the job's cursor past them. done
// is true once the catalog is covered; the catalog-wide frequencies are then
// refreshed. Safe to run from several workers (the job row is locked per batch).
func (s *Store) BackfillVideoLemmas(ctx context.Context, batch int) (counted int, done bool, err error) {
	finished := false // this call completed the job
	err = s.Tx(ctx, func(tx pgx.Tx) error {
		var cursor string
		var doneAt *time.Time
		err := tx.QueryRow(ctx, `SELECT cursor, done_at FROM maintenance_jobs WHERE job = $1 FOR UPDATE`, VideoLemmasBackfill).
			Scan(&cursor, &doneAt)
		if errors.Is(err, pgx.ErrNoRows) || (err == nil && doneAt != nil) {
			done = true
			return nil
		}
		if err != nil {
			return err
		}
		var last string
		var seen int
		err = tx.QueryRow(ctx, `
			WITH b AS (SELECT id FROM videos WHERE id > $1 ORDER BY id LIMIT $2),
			todo AS (SELECT id FROM b
			         WHERE EXISTS (SELECT 1 FROM subtitle_tracks st WHERE st.video_id = b.id AND st.lang = 'en')
			           AND NOT EXISTS (SELECT 1 FROM video_lemmas vl WHERE vl.video_id = b.id)),
			counted AS (SELECT count(*) AS n FROM todo CROSS JOIN LATERAL video_lemmas_refresh(todo.id) f)
			SELECT COALESCE((SELECT max(id) FROM b), ''), (SELECT count(*) FROM b)::int, (SELECT n FROM counted)::int`,
			cursor, batch).Scan(&last, &seen, &counted)
		if err != nil {
			return err
		}
		done = seen < batch
		finished = done
		if last == "" {
			last = cursor
		}
		_, err = tx.Exec(ctx, `
			UPDATE maintenance_jobs SET cursor = $2, done_at = CASE WHEN $3 THEN now() END, updated_at = now()
			WHERE job = $1`, VideoLemmasBackfill, last, done)
		return err
	})
	if err == nil && finished {
		err = s.RefreshLemmaDF(ctx)
	}
	return counted, done, err
}
