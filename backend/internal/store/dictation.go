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

// ErrDictationDay means a completion was reported for a day that is neither the
// learner's today nor yesterday.
var ErrDictationDay = errors.New("dictation: day out of range")

// DictationTZChangeEvery is how often a learner's dictation UTC offset may change.
const DictationTZChangeEvery = 20 * time.Hour

// Valid UTC offsets in minutes (UTC-12 to UTC+14).
const (
	MinUTCOffset = -12 * 60
	MaxUTCOffset = 14 * 60
)

// effectiveOffset is the UTC offset days are counted in: the stored one, replaced by
// the device's when they differ and the stored one is old enough (or none is stored).
func effectiveOffset(stored *int16, changedAt time.Time, device int, now time.Time) (offset int, store bool) {
	if stored == nil {
		return device, true
	}
	if int(*stored) != device && !now.Before(changedAt.Add(DictationTZChangeEvery)) {
		return device, true
	}
	return int(*stored), false
}

// LocalDate is the date (UTC midnight) at now for a UTC offset in minutes.
func LocalDate(now time.Time, offsetMin int) time.Time {
	l := now.UTC().Add(time.Duration(offsetMin) * time.Minute)
	return time.Date(l.Year(), l.Month(), l.Day(), 0, 0, 0, 0, time.UTC)
}

type dictationTZ struct {
	offset    *int16
	changedAt time.Time
}

func readDictationTZ(ctx context.Context, q querier, user uuid.UUID) (dictationTZ, error) {
	var tz dictationTZ
	err := q.QueryRow(ctx, `SELECT offset_min, changed_at FROM dictation_tz WHERE user_id = $1`, user).Scan(&tz.offset, &tz.changedAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return dictationTZ{}, nil
	}
	return tz, err
}

// DictationToday returns the learner's dictation day at now (from the stored UTC
// offset, or deviceOffset as RecordDictation would adopt it) and how many sentences
// they finished on it. It changes nothing.
func (s *Store) DictationToday(ctx context.Context, user uuid.UUID, now time.Time, deviceOffset int) (day time.Time, used int, err error) {
	tz, err := readDictationTZ(ctx, s.Pool, user)
	if err != nil {
		return time.Time{}, 0, err
	}
	off, _ := effectiveOffset(tz.offset, tz.changedAt, deviceOffset, now)
	day = LocalDate(now, off)
	used, err = s.DictationUsed(ctx, user, day)
	return day, used, err
}

// RecordDictation stores one finished sentence and returns its day and how many the
// user has finished that day. The day is the learner's today, derived by the server
// from their stored UTC offset (deviceOffset is adopted at most every
// DictationTZChangeEvery), so at any moment only one day takes new sentences. A
// completion the app could not send yesterday (offline) may name yesterday and counts
// there; a day after today counts as today; anything older is ErrDictationDay.
// limit > 0 refuses a new sentence once limit is reached (ErrDictationLimit, with the
// current count). The same key on the same day counts once, so a resent request is
// harmless. A per-user advisory lock makes the count check and the insert atomic
// without locking the users row.
func (s *Store) RecordDictation(ctx context.Context, user uuid.UUID, now time.Time, deviceOffset int, reported time.Time, key string, correct, total, limit int) (day time.Time, used int, err error) {
	limited := false
	err = s.Tx(ctx, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtextextended('dictation:' || $1::text, 0))`, user); err != nil {
			return err
		}
		tz, err := readDictationTZ(ctx, tx, user)
		if err != nil {
			return err
		}
		off, adopt := effectiveOffset(tz.offset, tz.changedAt, deviceOffset, now)
		if adopt {
			if _, err := tx.Exec(ctx, `
				INSERT INTO dictation_tz (user_id, offset_min, changed_at) VALUES ($1, $2, $3)
				ON CONFLICT (user_id) DO UPDATE SET offset_min = EXCLUDED.offset_min, changed_at = EXCLUDED.changed_at`,
				user, off, now); err != nil {
				return err
			}
		}
		today := LocalDate(now, off)
		switch {
		case reported.IsZero() || !reported.Before(today):
			day = today
		case reported.Equal(today.AddDate(0, 0, -1)):
			day = reported
		default:
			return ErrDictationDay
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
			limited = true // commit: an adopted offset is kept
			return nil
		}
		if _, err := tx.Exec(ctx, `INSERT INTO dictation_log (user_id, day, item_key, correct, total) VALUES ($1, $2, $3, $4, $5)`,
			user, day, key, correct, total); err != nil {
			return err
		}
		used++
		return nil
	})
	if err == nil && limited {
		err = ErrDictationLimit
	}
	return day, used, err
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
