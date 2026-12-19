package store

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

// AI explain (wave 2): shared first-answer cache, per-learner sessions and the
// lifetime Free counter.

// ErrExplainLimit means the learner has no Free AI explain use left.
var ErrExplainLimit = errors.New("explain: free uses exhausted")

// ErrFollowupLimit means the session already has its maximum number of follow-ups.
var ErrFollowupLimit = errors.New("explain: follow-up limit reached")

// ErrFocusLimit means the session already keeps its maximum number of word answers.
var ErrFocusLimit = errors.New("explain: word answer limit reached")

// ExplainKey identifies one shared first answer.
type ExplainKey struct {
	VideoID       string
	CueID         int
	Focus         string
	Lang          string
	PromptVersion string
}

// ExplainCached is a shared first answer.
type ExplainCached struct {
	ExplainKey
	Sentence  string
	Answer    json.RawMessage
	Model     string
	Usage     json.RawMessage
	CreatedAt time.Time
}

const explainCacheCols = `video_id, cue_id, focus, lang, prompt_version, sentence, answer, model, usage, created_at`

func scanExplainCached(r pgx.Row) (ExplainCached, error) {
	var c ExplainCached
	err := r.Scan(&c.VideoID, &c.CueID, &c.Focus, &c.Lang, &c.PromptVersion, &c.Sentence, &c.Answer, &c.Model, &c.Usage, &c.CreatedAt)
	return c, notFound(err)
}

// GetExplainCache returns the shared answer for k.
func (s *Store) GetExplainCache(ctx context.Context, k ExplainKey) (ExplainCached, error) {
	return scanExplainCached(s.db.QueryRow(ctx, `SELECT `+explainCacheCols+` FROM explain_cache
		WHERE video_id = $1 AND lang = $2 AND prompt_version = $3 AND cue_id = $4 AND focus = $5`,
		k.VideoID, k.Lang, k.PromptVersion, k.CueID, k.Focus))
}

// PutExplainCache stores a shared answer. If another request stored one first, that
// one wins and is returned, so every learner sees the same first answer. A row made
// for an older English line (the video was reprocessed) is replaced.
func (s *Store) PutExplainCache(ctx context.Context, c ExplainCached) (ExplainCached, error) {
	if c.Usage == nil {
		c.Usage = json.RawMessage(`{}`)
	}
	got, err := scanExplainCached(s.db.QueryRow(ctx, `
		INSERT INTO explain_cache (video_id, cue_id, focus, lang, prompt_version, sentence, answer, model, usage)
		VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9)
		ON CONFLICT (video_id, lang, prompt_version, cue_id, focus) DO UPDATE SET
			sentence = EXCLUDED.sentence, answer = EXCLUDED.answer, model = EXCLUDED.model,
			usage = EXCLUDED.usage, created_at = now()
		WHERE explain_cache.sentence <> EXCLUDED.sentence
		RETURNING `+explainCacheCols,
		c.VideoID, c.CueID, c.Focus, c.Lang, c.PromptVersion, c.Sentence, c.Answer, c.Model, c.Usage))
	if errors.Is(err, ErrNotFound) {
		// A row for the same line already existed (ON CONFLICT ... WHERE skipped it).
		return s.GetExplainCache(ctx, c.ExplainKey)
	}
	return got, err
}

// DeleteExplainCache removes one shared answer (forced regeneration).
func (s *Store) DeleteExplainCache(ctx context.Context, k ExplainKey) error {
	_, err := s.db.Exec(ctx, `DELETE FROM explain_cache
		WHERE video_id = $1 AND lang = $2 AND prompt_version = $3 AND cue_id = $4 AND focus = $5`,
		k.VideoID, k.Lang, k.PromptVersion, k.CueID, k.Focus)
	return err
}

// ExplainCachedSentences maps cue id -> English line of every shared sentence answer
// (no focus word) of a video, for resumable batch generation.
func (s *Store) ExplainCachedSentences(ctx context.Context, videoID, lang, version string) (map[int]string, error) {
	rows, err := s.db.Query(ctx, `SELECT cue_id, sentence FROM explain_cache
		WHERE video_id = $1 AND lang = $2 AND prompt_version = $3 AND focus = ''`, videoID, lang, version)
	if err != nil {
		return nil, err
	}
	defer rows.Close() // a Scan error returns early: the connection must go back to the pool
	out := map[int]string{}
	for rows.Next() {
		var id int
		var sent string
		if err := rows.Scan(&id, &sent); err != nil {
			return nil, err
		}
		out[id] = sent
	}
	return out, rows.Err()
}

// ExplainCacheForVideo returns every shared sentence answer of a video (static export).
func (s *Store) ExplainCacheForVideo(ctx context.Context, videoID, lang, version string) ([]ExplainCached, error) {
	rows, err := s.db.Query(ctx, `SELECT `+explainCacheCols+` FROM explain_cache
		WHERE video_id = $1 AND lang = $2 AND prompt_version = $3 AND focus = '' ORDER BY cue_id`, videoID, lang, version)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (ExplainCached, error) { return scanExplainCached(r) })
}

// ExplainFollowup is one follow-up question and its answer.
type ExplainFollowup struct {
	Key      string          `json:"key"`
	Question string          `json:"q"`
	Answer   json.RawMessage `json:"answer"`
	At       time.Time       `json:"at"`
}

// ExplainSession is one learner's explanation of one line (one Free use): the first
// answer (Focus/Answer), answers about other words of the line, and follow-ups.
type ExplainSession struct {
	ID             uuid.UUID
	UserID         uuid.UUID
	IdempotencyKey string
	VideoID        string
	CueID          int
	Focus          string
	Lang           string
	Sentence       string
	Translation    string
	Answer         json.RawMessage
	Followups      []ExplainFollowup
	FocusAnswers   map[string]json.RawMessage // other words asked about in the same line
	Free           bool
	CreatedAt      time.Time
}

const explainSessionCols = `id, user_id, idempotency_key, video_id, cue_id, focus, lang, sentence, translation, answer, followups, focus_answers, free, created_at`

func scanExplainSession(r pgx.Row) (ExplainSession, error) {
	var e ExplainSession
	err := r.Scan(&e.ID, &e.UserID, &e.IdempotencyKey, &e.VideoID, &e.CueID, &e.Focus, &e.Lang, &e.Sentence, &e.Translation,
		&e.Answer, &e.Followups, &e.FocusAnswers, &e.Free, &e.CreatedAt)
	if e.Followups == nil {
		e.Followups = []ExplainFollowup{}
	}
	if e.FocusAnswers == nil {
		e.FocusAnswers = map[string]json.RawMessage{}
	}
	return e, notFound(err)
}

// FindExplainSession returns the learner's session started with idempotency key, or
// their earlier session on the same line (opening a line again, about any word, is
// free).
func (s *Store) FindExplainSession(ctx context.Context, user uuid.UUID, key, videoID string, cueID int, lang string) (ExplainSession, error) {
	return findExplainSession(ctx, s.db, user, key, videoID, cueID, lang)
}

type querier interface {
	QueryRow(ctx context.Context, sql string, args ...any) pgx.Row
}

func findExplainSession(ctx context.Context, q querier, user uuid.UUID, key, videoID string, cueID int, lang string) (ExplainSession, error) {
	return scanExplainSession(q.QueryRow(ctx, `SELECT `+explainSessionCols+` FROM explain_sessions
		WHERE user_id = $1 AND (idempotency_key = $2 OR (video_id = $3 AND cue_id = $4 AND lang = $5))
		ORDER BY (idempotency_key = $2) DESC LIMIT 1`, user, key, videoID, cueID, lang))
}

// AddExplainFocus keeps the answer about another word of the session's line (no Free
// use is charged for it), at most max words per session. A word already kept keeps
// its first answer. Returns the updated session.
func (s *Store) AddExplainFocus(ctx context.Context, user, id uuid.UUID, focus string, answer json.RawMessage, max int) (ExplainSession, error) {
	e, err := scanExplainSession(s.db.QueryRow(ctx, `
		UPDATE explain_sessions SET focus_answers = focus_answers || jsonb_build_object($3::text, $4::jsonb)
		WHERE id = $1 AND user_id = $2 AND NOT focus_answers ? $3
		  AND (SELECT count(*) FROM jsonb_object_keys(focus_answers)) < $5
		RETURNING `+explainSessionCols, id, user, focus, answer, max))
	if !errors.Is(err, ErrNotFound) {
		return e, err
	}
	cur, err := s.GetExplainSession(ctx, user, id)
	if err != nil {
		return cur, err
	}
	if _, ok := cur.FocusAnswers[focus]; ok {
		return cur, nil
	}
	return cur, ErrFocusLimit
}

// GetExplainSession loads a session owned by user.
func (s *Store) GetExplainSession(ctx context.Context, user, id uuid.UUID) (ExplainSession, error) {
	return scanExplainSession(s.db.QueryRow(ctx, `SELECT `+explainSessionCols+` FROM explain_sessions
		WHERE id = $1 AND user_id = $2`, id, user))
}

// CreateExplainSession stores a new session. A session marked Free consumes one of
// the user's freeLimit lifetime uses in the same transaction: the counter update is
// a single conditional upsert, so concurrent requests can never go over the limit.
// When the same idempotency key or the same line (any focus word) already has a
// session, that one is returned with created = false and nothing is counted.
func (s *Store) CreateExplainSession(ctx context.Context, e ExplainSession, freeLimit int) (out ExplainSession, created bool, err error) {
	if e.Followups == nil {
		e.Followups = []ExplainFollowup{}
	}
	err = s.Tx(ctx, func(tx pgx.Tx) error {
		row, err := scanExplainSession(tx.QueryRow(ctx, `
			INSERT INTO explain_sessions (id, user_id, idempotency_key, video_id, cue_id, focus, lang, sentence, translation, answer, followups, free)
			VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12)
			ON CONFLICT DO NOTHING
			RETURNING `+explainSessionCols,
			e.ID, e.UserID, e.IdempotencyKey, e.VideoID, e.CueID, e.Focus, e.Lang, e.Sentence, e.Translation, e.Answer, e.Followups, e.Free))
		if errors.Is(err, ErrNotFound) {
			out, err = findExplainSession(ctx, tx, e.UserID, e.IdempotencyKey, e.VideoID, e.CueID, e.Lang)
			return err
		}
		if err != nil {
			return err
		}
		if e.Free {
			var used int
			err := tx.QueryRow(ctx, `
				INSERT INTO explain_usage (user_id, free_used) VALUES ($1, 1)
				ON CONFLICT (user_id) DO UPDATE SET free_used = explain_usage.free_used + 1
				WHERE explain_usage.free_used < $2
				RETURNING free_used`, e.UserID, freeLimit).Scan(&used)
			if errors.Is(err, pgx.ErrNoRows) || (err == nil && used > freeLimit) {
				return ErrExplainLimit
			}
			if err != nil {
				return err
			}
		}
		out, created = row, true
		return nil
	})
	return out, created, err
}

// ExplainFreeUsed returns how many lifetime Free uses the user has consumed.
func (s *Store) ExplainFreeUsed(ctx context.Context, user uuid.UUID) (int, error) {
	var n int
	err := s.db.QueryRow(ctx, `SELECT COALESCE((SELECT free_used FROM explain_usage WHERE user_id = $1), 0)`, user).Scan(&n)
	return n, err
}

// ExplainSessionsSince counts the user's sessions created at or after since.
func (s *Store) ExplainSessionsSince(ctx context.Context, user uuid.UUID, since time.Time) (int, error) {
	var n int
	err := s.db.QueryRow(ctx, `SELECT count(*) FROM explain_sessions WHERE user_id = $1 AND created_at >= $2`, user, since).Scan(&n)
	return n, err
}

// AppendExplainFollowup adds a follow-up to a session, at most max per session. A
// follow-up whose key is already stored is not added again (retries); the current
// list is returned either way.
func (s *Store) AppendExplainFollowup(ctx context.Context, user, id uuid.UUID, f ExplainFollowup, max int) ([]ExplainFollowup, error) {
	item, err := json.Marshal([]ExplainFollowup{f})
	if err != nil {
		return nil, err
	}
	var out []ExplainFollowup
	err = s.db.QueryRow(ctx, `
		UPDATE explain_sessions SET followups = followups || $3::jsonb
		WHERE id = $1 AND user_id = $2 AND jsonb_array_length(followups) < $4
		  AND NOT followups @> jsonb_build_array(jsonb_build_object('key', $5::text))
		RETURNING followups`, id, user, item, max, f.Key).Scan(&out)
	if err == nil {
		return out, nil
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return nil, err
	}
	cur, err := s.GetExplainSession(ctx, user, id)
	if err != nil {
		return nil, err
	}
	for _, x := range cur.Followups {
		if x.Key == f.Key {
			return cur.Followups, nil
		}
	}
	return cur.Followups, ErrFollowupLimit
}
