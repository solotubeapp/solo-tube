package store

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"math"
	"slices"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

// ---------------------------------------------------------------- saved words + flashcards

// ErrWordLimit is returned when a Free account already keeps the maximum number of words.
var ErrWordLimit = errors.New("saved word limit reached")

// FreeSavedWords is the Free plan cap on saved words (plan: Free/Premium).
const FreeSavedWords = 50

// Words saved on a device before sync existed (wave 1) are grandfathered: the app
// uploads them once, marked legacy, and a Free account keeps them past the cap. The
// allowance is bounded so it cannot become a way around the cap: it is open for
// LegacyWordsWindow from the account's first legacy upload, only for words saved
// before that upload began, and up to LegacyWordsMax live words in all.
const (
	LegacyWordsWindow = 7 * 24 * time.Hour
	LegacyWordsMax    = 500
)

// lockWords serialises every writer of one learner's words and reviews until the
// transaction ends. Each write takes the next value of a global sequence as its rev,
// and the sync cursor is "everything after rev N"; holding this lock from before the
// rev is taken until commit means one learner's revs always commit in increasing
// order, so a pull can never move its cursor past a change that commits later.
// Lock order (deadlock freedom): these advisory locks first, ascending by user id
// when a transaction needs several, then any row locks.
func lockWords(ctx context.Context, tx pgx.Tx, users ...uuid.UUID) error {
	ids := slices.Clone(users)
	slices.SortFunc(ids, func(a, b uuid.UUID) int { return bytes.Compare(a[:], b[:]) })
	ids = slices.Compact(ids)
	for _, id := range ids {
		if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtextextended('words:' || $1::text, 0))`, id); err != nil {
			return err
		}
	}
	return nil
}

// FSRS card states, as stored and sent to the app.
const (
	CardLearning   = 1
	CardReview     = 2
	CardRelearning = 3
)

// Card is the FSRS scheduling state of a saved word.
type Card struct {
	State      int16      `json:"state"`
	Step       *int16     `json:"step"`
	Stability  *float64   `json:"stability"`
	Difficulty *float64   `json:"difficulty"`
	Due        time.Time  `json:"due"`
	LastReview *time.Time `json:"last_review"`
	Reps       int32      `json:"reps"`
	Lapses     int32      `json:"lapses"`
}

// Word is one saved word with its flashcard. Deleted words are sent as tombstones so
// other devices drop them too.
type Word struct {
	Lemma    string          `json:"lemma"`
	Lang     string          `json:"lang"`
	Word     string          `json:"word"`
	Entry    json.RawMessage `json:"entry"`
	Sentence string          `json:"sentence"`
	VideoID  string          `json:"video_id"`
	At       float32         `json:"at"`
	SavedAt  time.Time       `json:"saved_at"`
	Card     Card            `json:"card"`
	Rev      int64           `json:"rev"`
	Deleted  bool            `json:"deleted"`
}

// WordInput is what the app sends when it saves a word.
type WordInput struct {
	Lemma    string
	Lang     string
	Word     string
	Entry    json.RawMessage
	Sentence string
	VideoID  string
	At       float32
	SavedAt  time.Time
	// Legacy marks the one-time upload of a word saved before sync existed (see
	// LegacyWordsWindow): it may go past the Free cap while that allowance lasts.
	Legacy bool
}

const wordCols = `lemma, lang, word, entry, sentence, video_id, at_sec, saved_at,
	card_state, card_step, stability, difficulty, due, last_review, reps, lapses, rev, deleted_at IS NOT NULL`

func scanWord(row pgx.Row) (Word, error) {
	var w Word
	var stab, diff *float32
	err := row.Scan(&w.Lemma, &w.Lang, &w.Word, &w.Entry, &w.Sentence, &w.VideoID, &w.At, &w.SavedAt,
		&w.Card.State, &w.Card.Step, &stab, &diff, &w.Card.Due, &w.Card.LastReview, &w.Card.Reps, &w.Card.Lapses,
		&w.Rev, &w.Deleted)
	if stab != nil {
		v := float64(*stab)
		w.Card.Stability = &v
	}
	if diff != nil {
		v := float64(*diff)
		w.Card.Difficulty = &v
	}
	return w, err
}

// WordsSince returns the user's words changed after rev (tombstones included), oldest
// change first, at most limit rows. The last row's Rev is the next cursor.
func (s *Store) WordsSince(ctx context.Context, userID uuid.UUID, since int64, limit int) ([]Word, error) {
	rows, err := s.Pool.Query(ctx, `SELECT `+wordCols+` FROM user_words
		WHERE user_id = $1 AND rev > $2 ORDER BY rev LIMIT $3`, userID, since, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Word{}
	for rows.Next() {
		w, err := scanWord(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, w)
	}
	return out, rows.Err()
}

// CountWords counts the user's saved (not deleted) words.
func (s *Store) CountWords(ctx context.Context, userID uuid.UUID) (int, error) {
	var n int
	err := s.Pool.QueryRow(ctx, `SELECT count(*) FROM user_words WHERE user_id = $1 AND deleted_at IS NULL`, userID).Scan(&n)
	return n, err
}

// SaveWord saves a word, or refreshes the snapshot of one already saved. Saving a word
// that was deleted brings it back with its flashcard history. limit > 0 caps the number
// of saved words (Free plan); an already saved word never counts against it, and a
// legacy upload may go past it (LegacyWordsWindow). Writers of the same user are
// serialised (lockWords), so two devices cannot both slip past the cap.
func (s *Store) SaveWord(ctx context.Context, userID uuid.UUID, in WordInput, limit int) (Word, error) {
	var out Word
	err := s.Tx(ctx, func(tx pgx.Tx) error {
		if err := lockWords(ctx, tx, userID); err != nil {
			return err
		}
		var live bool
		err := tx.QueryRow(ctx, `SELECT deleted_at IS NULL FROM user_words WHERE user_id = $1 AND lemma = $2`, userID, in.Lemma).Scan(&live)
		if err != nil && !errors.Is(err, pgx.ErrNoRows) {
			return err
		}
		var windowStart *time.Time
		if in.Legacy {
			// The first legacy upload opens the account's window (kept afterwards).
			if err := tx.QueryRow(ctx, `UPDATE users SET legacy_words_at = COALESCE(legacy_words_at, now())
				WHERE id = $1 RETURNING legacy_words_at`, userID).Scan(&windowStart); err != nil {
				return notFound(err)
			}
		}
		if !live && limit > 0 {
			var n int
			if err := tx.QueryRow(ctx, `SELECT count(*) FROM user_words WHERE user_id = $1 AND deleted_at IS NULL`, userID).Scan(&n); err != nil {
				return err
			}
			if n >= limit && !legacyAllowed(in, windowStart, n, time.Now()) {
				return ErrWordLimit
			}
		}
		entry := in.Entry
		if len(entry) == 0 {
			entry = json.RawMessage(`{}`)
		}
		// Re-sending an unchanged live word (a retried request) changes nothing, so other
		// devices are not asked to download it again.
		_, err = tx.Exec(ctx, `
			INSERT INTO user_words (user_id, lemma, lang, word, entry, sentence, video_id, at_sec, saved_at, due)
			VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $9)
			ON CONFLICT (user_id, lemma) DO UPDATE SET
				lang = EXCLUDED.lang, word = EXCLUDED.word, entry = EXCLUDED.entry, sentence = EXCLUDED.sentence,
				video_id = EXCLUDED.video_id, at_sec = EXCLUDED.at_sec,
				saved_at = CASE WHEN user_words.deleted_at IS NULL THEN user_words.saved_at ELSE EXCLUDED.saved_at END,
				deleted_at = NULL, rev = nextval('user_words_rev_seq'), updated_at = now()
			WHERE user_words.deleted_at IS NOT NULL OR user_words.lang <> EXCLUDED.lang OR user_words.word <> EXCLUDED.word
				OR user_words.entry <> EXCLUDED.entry OR user_words.sentence <> EXCLUDED.sentence
				OR user_words.video_id <> EXCLUDED.video_id OR user_words.at_sec <> EXCLUDED.at_sec`,
			userID, in.Lemma, in.Lang, in.Word, entry, in.Sentence, in.VideoID, in.At, in.SavedAt)
		if err != nil {
			return err
		}
		out, err = scanWord(tx.QueryRow(ctx, `SELECT `+wordCols+` FROM user_words WHERE user_id = $1 AND lemma = $2`, userID, in.Lemma))
		return err
	})
	return out, err
}

// legacyAllowed reports whether a legacy upload may go past the Free cap: inside the
// account's window, for a word saved before the window opened (an hour of clock skew
// allowed), while the account keeps fewer than LegacyWordsMax words.
func legacyAllowed(in WordInput, windowStart *time.Time, live int, now time.Time) bool {
	return in.Legacy && windowStart != nil && live < LegacyWordsMax &&
		now.Before(windowStart.Add(LegacyWordsWindow)) && !in.SavedAt.After(windowStart.Add(time.Hour))
}

// DeleteWord soft-deletes a saved word (idempotent). The flashcard state is kept so
// saving the word again restores it.
func (s *Store) DeleteWord(ctx context.Context, userID uuid.UUID, lemma string) error {
	return s.Tx(ctx, func(tx pgx.Tx) error {
		if err := lockWords(ctx, tx, userID); err != nil {
			return err
		}
		_, err := tx.Exec(ctx, `
			UPDATE user_words SET deleted_at = now(), rev = nextval('user_words_rev_seq'), updated_at = now()
			WHERE user_id = $1 AND lemma = $2 AND deleted_at IS NULL`, userID, lemma)
		return err
	})
}

// Review is one flashcard answer and the card state the app computed from it.
type Review struct {
	ID         uuid.UUID
	Lemma      string
	Rating     int16 // 1 = Again ("Study again"), 3 = Good ("Got it")
	ReviewedAt time.Time
	DurationMs *int32
	Card       Card
}

// FSRS bounds the server enforces on cards computed by the app.
const (
	minStability  = 0.001
	maxStability  = 36500
	minDifficulty = 1
	maxDifficulty = 10
	maxIntervalD  = 36500
)

// ClampCard makes an app-computed card safe to store: known state, stability and
// difficulty inside the FSRS ranges, due no earlier than the review and at most the
// maximum interval after it, last review = the review time.
func ClampCard(c Card, reviewedAt time.Time) Card {
	if c.State < CardLearning || c.State > CardRelearning {
		c.State = CardLearning
	}
	if c.State == CardReview {
		c.Step = nil
	} else if c.Step == nil || *c.Step < 0 || *c.Step > 10 {
		z := int16(0)
		c.Step = &z
	}
	clampF := func(p *float64, lo, hi, def float64) *float64 {
		v := def
		if p != nil && !math.IsNaN(*p) && !math.IsInf(*p, 0) {
			v = math.Min(math.Max(*p, lo), hi)
		}
		return &v
	}
	c.Stability = clampF(c.Stability, minStability, maxStability, minStability)
	c.Difficulty = clampF(c.Difficulty, minDifficulty, maxDifficulty, 5)
	if c.Due.Before(reviewedAt) {
		c.Due = reviewedAt
	}
	if limit := reviewedAt.Add(maxIntervalD * 24 * time.Hour); c.Due.After(limit) {
		c.Due = limit
	}
	r := reviewedAt
	c.LastReview = &r
	c.Reps = max(0, min(c.Reps, 100_000))
	c.Lapses = max(0, min(c.Lapses, c.Reps))
	return c
}

// ApplyReviews stores a batch of reviews. A review id seen before is skipped, so the
// app can resend a batch safely. The card moves to a review's state only when that
// review is the newest one for the word, so batches from two devices arriving out of
// order still end on the latest answer. Returns how many reviews were new.
func (s *Store) ApplyReviews(ctx context.Context, userID uuid.UUID, reviews []Review) (int, error) {
	if len(reviews) == 0 {
		return 0, nil
	}
	// One statement per review (log insert + card update only if the insert was new),
	// all sent in a single round trip.
	b := &pgx.Batch{}
	for _, rv := range reviews {
		c := ClampCard(rv.Card, rv.ReviewedAt)
		b.Queue(`
			WITH ins AS (
				INSERT INTO word_reviews (id, user_id, lemma, rating, reviewed_at, duration_ms, card_state, stability, difficulty, due)
				VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)
				ON CONFLICT (id) DO NOTHING
				RETURNING 1
			), upd AS (
				UPDATE user_words SET card_state = $7, card_step = $11, stability = $8, difficulty = $9, due = $10,
					last_review = $5, reps = GREATEST(reps + 1, $12), lapses = GREATEST(lapses, $13),
					rev = nextval('user_words_rev_seq'), updated_at = now()
				WHERE user_id = $2 AND lemma = $3 AND (last_review IS NULL OR last_review <= $5) AND EXISTS (SELECT 1 FROM ins)
				RETURNING 1
			)
			SELECT count(*) FROM ins`,
			rv.ID, userID, rv.Lemma, rv.Rating, rv.ReviewedAt, rv.DurationMs, c.State, *c.Stability, *c.Difficulty, c.Due,
			c.Step, c.Reps, c.Lapses)
	}
	n := 0
	err := s.Tx(ctx, func(tx pgx.Tx) error {
		n = 0
		if err := lockWords(ctx, tx, userID); err != nil {
			return err
		}
		br := tx.SendBatch(ctx, b)
		for range reviews {
			var k int
			if err := br.QueryRow().Scan(&k); err != nil {
				br.Close()
				return err
			}
			n += k
		}
		return br.Close()
	})
	return n, err
}

// mergeLearnerState moves a guest's words, reviews and activity days into the account
// (inside MergeUsers' transaction, which holds lockWords for both users). For a word
// both have, the one used most recently wins; a word deleted on one side comes back if
// the other side still has it. limit > 0 (a Free account) bounds the words the merge
// adds: the account ends with at most the larger of the cap and either side's own
// number of words (so nobody loses words they already kept, grandfathered ones
// included, but two lists cannot be added up past the cap). The guest's most recently
// used words go first; the rest stay on the device that signed in (the app keeps
// words the server refuses and shows them as over the limit).
func mergeLearnerState(ctx context.Context, tx pgx.Tx, from, into uuid.UUID, limit int) error {
	stmts := []string{
		`WITH counts AS (
		   SELECT count(*) FILTER (WHERE user_id = $2) AS mine, count(*) FILTER (WHERE user_id = $1) AS theirs
		   FROM user_words WHERE user_id IN ($1, $2) AND deleted_at IS NULL
		 ), room AS (
		   SELECT CASE WHEN $3::int <= 0 THEN NULL ELSE GREATEST($3::int, mine, theirs) - mine END AS n FROM counts
		 ), src AS (
		   SELECT g.*, (g.deleted_at IS NULL AND (t.lemma IS NULL OR t.deleted_at IS NOT NULL)) AS adds
		   FROM user_words g LEFT JOIN user_words t ON t.user_id = $2 AND t.lemma = g.lemma
		   WHERE g.user_id = $1
		 ), ranked AS (
		   SELECT src.*, row_number() OVER (PARTITION BY adds ORDER BY COALESCE(last_review, saved_at) DESC, lemma) AS pos FROM src
		 )
		 INSERT INTO user_words (user_id, lemma, lang, word, entry, sentence, video_id, at_sec, saved_at, card_state, card_step,
		     stability, difficulty, due, last_review, reps, lapses, updated_at, deleted_at)
		   SELECT $2, lemma, lang, word, entry, sentence, video_id, at_sec, saved_at, card_state, card_step,
		     stability, difficulty, due, last_review, reps, lapses, updated_at, deleted_at
		   FROM ranked, room WHERE NOT ranked.adds OR room.n IS NULL OR ranked.pos <= room.n
		   ON CONFLICT (user_id, lemma) DO UPDATE SET
		     lang = EXCLUDED.lang, word = EXCLUDED.word, entry = EXCLUDED.entry, sentence = EXCLUDED.sentence,
		     video_id = EXCLUDED.video_id, at_sec = EXCLUDED.at_sec, saved_at = EXCLUDED.saved_at,
		     card_state = EXCLUDED.card_state, card_step = EXCLUDED.card_step, stability = EXCLUDED.stability,
		     difficulty = EXCLUDED.difficulty, due = EXCLUDED.due, last_review = EXCLUDED.last_review,
		     reps = EXCLUDED.reps, lapses = EXCLUDED.lapses, deleted_at = EXCLUDED.deleted_at,
		     rev = nextval('user_words_rev_seq'), updated_at = now()
		   WHERE EXCLUDED.deleted_at IS NULL AND (user_words.deleted_at IS NOT NULL
		     OR COALESCE(EXCLUDED.last_review, EXCLUDED.saved_at) > COALESCE(user_words.last_review, user_words.saved_at))`,
		`UPDATE word_reviews SET user_id = $2 WHERE user_id = $1`,
		`INSERT INTO activity_days (user_id, day, watch_sec, reviews, dictation, updated_at)
		   SELECT $2, day, watch_sec, reviews, dictation, updated_at FROM activity_days WHERE user_id = $1
		   ON CONFLICT (user_id, day) DO UPDATE SET
		     watch_sec = GREATEST(activity_days.watch_sec, EXCLUDED.watch_sec),
		     reviews = GREATEST(activity_days.reviews, EXCLUDED.reviews),
		     dictation = GREATEST(activity_days.dictation, EXCLUDED.dictation),
		     updated_at = now()`,
	}
	if _, err := tx.Exec(ctx, stmts[0], from, into, limit); err != nil {
		return err
	}
	for _, q := range stmts[1:] {
		if _, err := tx.Exec(ctx, q, from, into); err != nil {
			return err
		}
	}
	return nil
}

// ---------------------------------------------------------------- streak

// Activity thresholds: a day counts when the learner watched a minute of video,
// reviewed a flashcard or wrote a dictation sentence.
const (
	ActiveWatchSec  = 60
	ActiveReviews   = 1
	ActiveDictation = 1
)

// ActivityDay is the app's running total for one of the learner's local days.
type ActivityDay struct {
	Day       time.Time // date only (UTC midnight)
	WatchSec  int32
	Reviews   int32
	Dictation int32
}

// RecordActivity stores daily totals. Totals only grow, so a resent report is a no-op.
func (s *Store) RecordActivity(ctx context.Context, userID uuid.UUID, days []ActivityDay) error {
	if len(days) == 0 {
		return nil
	}
	b := &pgx.Batch{}
	for _, d := range days {
		b.Queue(`
			INSERT INTO activity_days (user_id, day, watch_sec, reviews, dictation) VALUES ($1, $2, $3, $4, $5)
			ON CONFLICT (user_id, day) DO UPDATE SET
				watch_sec = GREATEST(activity_days.watch_sec, EXCLUDED.watch_sec),
				reviews = GREATEST(activity_days.reviews, EXCLUDED.reviews),
				dictation = GREATEST(activity_days.dictation, EXCLUDED.dictation),
				updated_at = now()`, userID, d.Day, d.WatchSec, d.Reviews, d.Dictation)
	}
	return s.Pool.SendBatch(ctx, b).Close()
}

// Streak summarises the learner's active days.
type Streak struct {
	Current     int      `json:"current"`
	Best        int      `json:"best"`
	TodayActive bool     `json:"today_active"`
	Today       string   `json:"today"`
	Days        []string `json:"days"` // active days since `from`, YYYY-MM-DD ascending
}

// ActiveDays lists every day the user was active, ascending.
func (s *Store) ActiveDays(ctx context.Context, userID uuid.UUID) ([]time.Time, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT day FROM activity_days
		WHERE user_id = $1 AND (watch_sec >= $2 OR reviews >= $3 OR dictation >= $4)
		ORDER BY day`, userID, ActiveWatchSec, ActiveReviews, ActiveDictation)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []time.Time
	for rows.Next() {
		var d time.Time
		if err := rows.Scan(&d); err != nil {
			return nil, err
		}
		out = append(out, d)
	}
	return out, rows.Err()
}

// GetStreak computes the streak for the learner whose local date is today. Days in
// the summary start at from (inclusive).
func (s *Store) GetStreak(ctx context.Context, userID uuid.UUID, today, from time.Time) (Streak, error) {
	days, err := s.ActiveDays(ctx, userID)
	if err != nil {
		return Streak{}, err
	}
	st := ComputeStreak(days, today)
	st.Days = []string{}
	for _, d := range days {
		if !d.Before(from) && !d.After(today) {
			st.Days = append(st.Days, d.Format(time.DateOnly))
		}
	}
	return st, nil
}

// ComputeStreak returns the current and best runs of consecutive active days. The
// current run ends today, or yesterday while today has no activity yet (the streak is
// still alive until the day is over). Days after today are ignored.
func ComputeStreak(days []time.Time, today time.Time) Streak {
	dayNum := func(t time.Time) int64 {
		return time.Date(t.Year(), t.Month(), t.Day(), 0, 0, 0, 0, time.UTC).Unix() / 86400
	}
	t := dayNum(today)
	st := Streak{Today: time.Date(today.Year(), today.Month(), today.Day(), 0, 0, 0, 0, time.UTC).Format(time.DateOnly)}
	run, prev := 0, int64(math.MinInt64)
	for _, d := range days {
		n := dayNum(d)
		if n > t || n == prev {
			continue
		}
		if n == prev+1 {
			run++
		} else {
			run = 1
		}
		prev = n
		st.Best = max(st.Best, run)
		if n == t {
			st.TodayActive = true
		}
	}
	if prev == t || prev == t-1 {
		st.Current = run
	}
	return st
}
