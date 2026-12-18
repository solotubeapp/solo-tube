package store

import (
	"context"
	"errors"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

// Dictation (wave 2): sentences finished per learner per local day.

// ErrDictationLimit means the learner already finished the Free number of sentences today.
var ErrDictationLimit = errors.New("dictation: daily limit reached")

// RecordDictation stores one finished sentence for day and returns how many the user
// has finished that day. limit > 0 refuses a new sentence once limit is reached
// (ErrDictationLimit, with the current count). The same key on the same day counts
// once, so a resent request is harmless. A per-user advisory lock makes the count
// check and the insert atomic without locking the users row.
func (s *Store) RecordDictation(ctx context.Context, user uuid.UUID, day time.Time, key string, correct, total, limit int) (used int, err error) {
	err = s.Tx(ctx, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtextextended('dictation:' || $1::text, 0))`, user); err != nil {
			return err
		}
		var exists bool
		if err := tx.QueryRow(ctx, `
			SELECT count(*), bool_or(item_key = $3) IS TRUE FROM dictation_log WHERE user_id = $1 AND day = $2`,
			user, day, key).Scan(&used, &exists); err != nil {
			return err
		}
		if exists {
			return nil
		}
		if limit > 0 && used >= limit {
			return ErrDictationLimit
		}
		if _, err := tx.Exec(ctx, `INSERT INTO dictation_log (user_id, day, item_key, correct, total) VALUES ($1, $2, $3, $4, $5)`,
			user, day, key, correct, total); err != nil {
			return err
		}
		used++
		return nil
	})
	return used, err
}

// DictationUsed returns how many sentences the user finished on day.
func (s *Store) DictationUsed(ctx context.Context, user uuid.UUID, day time.Time) (int, error) {
	var n int
	err := s.Pool.QueryRow(ctx, `SELECT count(*) FROM dictation_log WHERE user_id = $1 AND day = $2`, user, day).Scan(&n)
	return n, err
}

// RecentlyWatched lists the user's most recently watched ready videos (dictation
// sentences come from them).
func (s *Store) RecentlyWatched(ctx context.Context, user uuid.UUID, limit int) ([]VideoCard, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT `+cardColumns+`
		FROM watch_progress wp
		JOIN videos v ON v.id = wp.video_id AND v.status = 'ready'
		JOIN channels c ON c.id = v.channel_id
		WHERE wp.user_id = $1 AND wp.position_sec > 20
		ORDER BY wp.updated_at DESC LIMIT $2`, user, limit)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, scanCard)
}
