package store

import (
	"context"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

// Detailed progress stats (wave 3, Premium).

// MasteredStabilityDays matches the app: a card is mastered once FSRS expects it to be
// remembered for three weeks.
const MasteredStabilityDays = 21

// StatsDay is one learner-local day of the detailed stats.
type StatsDay struct {
	Day      string `json:"day"` // YYYY-MM-DD
	WatchSec int    `json:"watch_sec"`
	Reviews  int    `json:"reviews"`
	Correct  int    `json:"correct"` // reviews not answered "Again"
	Saved    int    `json:"saved"`   // words saved that day
}

// LearningStats is the Premium "Your progress" page.
type LearningStats struct {
	Days         []StatsDay `json:"days"` // oldest first, every day present
	WordsSaved   int        `json:"words_saved"`
	WordsLearned int        `json:"words_learned"` // mastered cards
	Reviews      int        `json:"reviews"`       // in the period
	Correct      int        `json:"correct"`
	WatchSec     int        `json:"watch_sec"` // in the period
}

// Stats returns the learner's days from..to (local dates; offsetMin converts review
// and save times to them) and their word totals. One query per part, all indexed by
// user (watch_days / activity_days by key, word_reviews by (user_id, reviewed_at)).
func (s *Store) Stats(ctx context.Context, user uuid.UUID, from, to time.Time, offsetMin int) (LearningStats, error) {
	var st LearningStats
	watch, err := s.WatchTime(ctx, user, from, to)
	if err != nil {
		return st, err
	}
	idx := make(map[string]int, len(watch))
	st.Days = make([]StatsDay, len(watch))
	for i, w := range watch {
		st.Days[i] = StatsDay{Day: w.Day, WatchSec: w.WatchSec}
		idx[w.Day] = i
		st.WatchSec += w.WatchSec
	}
	off := time.Duration(offsetMin) * time.Minute
	lo, hi := from.Add(-off), to.AddDate(0, 0, 1).Add(-off) // local day bounds in UTC
	err = s.Tx(ctx, func(tx pgx.Tx) error {
		rows, err := tx.Query(ctx, `
			SELECT to_char(reviewed_at AT TIME ZONE 'UTC' + make_interval(mins => $4), 'YYYY-MM-DD'),
			       count(*)::int, count(*) FILTER (WHERE rating > 1)::int
			FROM word_reviews WHERE user_id = $1 AND reviewed_at >= $2 AND reviewed_at < $3
			GROUP BY 1`, user, lo, hi, offsetMin)
		if err != nil {
			return err
		}
		for rows.Next() {
			var day string
			var n, ok int
			if err := rows.Scan(&day, &n, &ok); err != nil {
				rows.Close()
				return err
			}
			if i, found := idx[day]; found {
				st.Days[i].Reviews, st.Days[i].Correct = n, ok
				st.Reviews += n
				st.Correct += ok
			}
		}
		rows.Close()
		if err := rows.Err(); err != nil {
			return err
		}
		rows, err = tx.Query(ctx, `
			SELECT to_char(saved_at AT TIME ZONE 'UTC' + make_interval(mins => $4), 'YYYY-MM-DD'), count(*)::int
			FROM user_words WHERE user_id = $1 AND deleted_at IS NULL AND saved_at >= $2 AND saved_at < $3
			GROUP BY 1`, user, lo, hi, offsetMin)
		if err != nil {
			return err
		}
		for rows.Next() {
			var day string
			var n int
			if err := rows.Scan(&day, &n); err != nil {
				rows.Close()
				return err
			}
			if i, found := idx[day]; found {
				st.Days[i].Saved = n
			}
		}
		rows.Close()
		if err := rows.Err(); err != nil {
			return err
		}
		return tx.QueryRow(ctx, `
			SELECT count(*)::int, count(*) FILTER (WHERE card_state = 2 AND stability >= $2 AND due > now())::int
			FROM user_words WHERE user_id = $1 AND deleted_at IS NULL`, user, MasteredStabilityDays).Scan(&st.WordsSaved, &st.WordsLearned)
	})
	return st, err
}
