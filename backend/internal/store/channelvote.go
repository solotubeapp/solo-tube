package store

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

// Channel vote (wave 3): learners suggest YouTube channels and vote weekly; the top
// channel of a week is added to the catalog by an admin (stctl channel-vote winner).

// Errors of the channel vote.
var (
	ErrVoteLimit  = errors.New("weekly vote limit reached")
	ErrVoteClosed = errors.New("suggestion is not open for votes")
)

// VoteWeeklyLimit is how many channels a learner can vote for each week.
const VoteWeeklyLimit = 3

var vnZone = time.FixedZone("ICT", 7*3600)

// VoteWeek returns the Monday 00:00 (Asia/Ho_Chi_Minh) that starts t's voting week.
func VoteWeek(t time.Time) time.Time {
	t = t.In(vnZone)
	d := time.Date(t.Year(), t.Month(), t.Day(), 0, 0, 0, 0, vnZone)
	return d.AddDate(0, 0, -((int(d.Weekday()) + 6) % 7))
}

func weekKey(week time.Time) string { return VoteWeek(week).Format(time.DateOnly) }

// ChannelSuggestion is a suggested channel as the vote screen shows it.
type ChannelSuggestion struct {
	ID           int64      `json:"id"`
	Input        string     `json:"input,omitempty"`
	ChannelID    *string    `json:"channel_id"`
	Handle       string     `json:"handle"`
	Title        string     `json:"title"`
	ThumbnailURL string     `json:"thumbnail_url"`
	Subscribers  int64      `json:"subscribers"`
	TopicID      *int16     `json:"topic_id"`
	LevelLabel   string     `json:"level_label"`
	Status       string     `json:"status"` // pending_review | open | rejected | won
	StatusReason string     `json:"status_reason,omitempty"`
	Votes        int        `json:"votes"`
	Voted        bool       `json:"voted"`
	WonWeek      *time.Time `json:"won_week,omitempty"`
	CreatedAt    time.Time  `json:"created_at"`
}

const suggestionCols = `s.id, s.input, s.channel_id, s.handle, s.title, s.thumbnail_url, s.subscribers, s.topic_id,
	s.level_label, s.status, s.status_reason, s.won_week, s.created_at`

func scanSuggestion(row pgx.Row, extra ...any) (ChannelSuggestion, error) {
	var c ChannelSuggestion
	dest := append([]any{&c.ID, &c.Input, &c.ChannelID, &c.Handle, &c.Title, &c.ThumbnailURL, &c.Subscribers, &c.TopicID,
		&c.LevelLabel, &c.Status, &c.StatusReason, &c.WonWeek, &c.CreatedAt}, extra...)
	err := row.Scan(dest...)
	return c, err
}

// NewSuggestion is a channel a learner suggested. Ref is the normalised key (see
// channel_suggestions.ref); Status is open when the channel was resolved and vetted,
// pending_review when it could not be checked.
type NewSuggestion struct {
	Ref, Input           string
	ChannelID            *string
	Handle, Title, Thumb string
	Subscribers          int64
	Status, StatusReason string
	SuggestedBy          uuid.UUID
}

// SuggestChannel stores a suggestion. A channel suggested before (same ref or channel
// id) is returned as it is, with created false.
func (s *Store) SuggestChannel(ctx context.Context, n NewSuggestion) (ChannelSuggestion, bool, error) {
	c, err := scanSuggestion(s.Pool.QueryRow(ctx, `
		INSERT INTO channel_suggestions AS s (ref, input, channel_id, handle, title, thumbnail_url, subscribers,
		                                    status, status_reason, suggested_by)
		VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)
		ON CONFLICT DO NOTHING
		RETURNING `+suggestionCols,
		n.Ref, n.Input, n.ChannelID, n.Handle, n.Title, n.Thumb, n.Subscribers, n.Status, n.StatusReason, n.SuggestedBy))
	if err == nil {
		return c, true, nil
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return c, false, err
	}
	c, err = scanSuggestion(s.Pool.QueryRow(ctx, `
		SELECT `+suggestionCols+` FROM channel_suggestions s
		WHERE s.ref = $1 OR ($2::text IS NOT NULL AND s.channel_id = $2)
		ORDER BY s.id LIMIT 1`, n.Ref, n.ChannelID))
	return c, false, notFound(err)
}

// FindChannelSuggestion returns an existing suggestion by ref or channel id.
func (s *Store) FindChannelSuggestion(ctx context.Context, ref string, channelID *string) (ChannelSuggestion, error) {
	c, err := scanSuggestion(s.Pool.QueryRow(ctx, `
		SELECT `+suggestionCols+` FROM channel_suggestions s
		WHERE s.ref = $1 OR ($2::text IS NOT NULL AND s.channel_id = $2)
		ORDER BY s.id LIMIT 1`, ref, channelID))
	return c, notFound(err)
}

// GetChannelSuggestion loads one suggestion.
func (s *Store) GetChannelSuggestion(ctx context.Context, id int64) (ChannelSuggestion, error) {
	c, err := scanSuggestion(s.Pool.QueryRow(ctx, `SELECT `+suggestionCols+` FROM channel_suggestions s WHERE s.id = $1`, id))
	return c, notFound(err)
}

// ChannelInCatalog reports whether a channel (by id, or by @handle) is already in the
// catalog and not removed.
func (s *Store) ChannelInCatalog(ctx context.Context, channelID, handle string) (bool, error) {
	var ok bool
	err := s.Pool.QueryRow(ctx, `
		SELECT EXISTS (SELECT 1 FROM channels WHERE id = $1 AND status <> 'removed')
		    OR ($2 <> '' AND EXISTS (SELECT 1 FROM channels WHERE lower(handle) = lower($2) AND handle IS NOT NULL AND status <> 'removed'))`,
		channelID, handle).Scan(&ok)
	return ok, err
}

// VoteResult is the state after a vote or unvote.
type VoteResult struct {
	Votes     int  `json:"votes"`      // the suggestion's votes this week
	VotesLeft int  `json:"votes_left"` // the learner's votes left this week
	Voted     bool `json:"voted"`
}

// VoteChannel records user's vote for a suggestion in week. Voting twice for the same
// channel is a no-op. A learner's votes are serialised by their quota row, so at most
// limit votes count in a week however many requests race.
func (s *Store) VoteChannel(ctx context.Context, week time.Time, user uuid.UUID, id int64, limit int) (VoteResult, error) {
	wk := weekKey(week)
	var res VoteResult
	err := s.Tx(ctx, func(tx pgx.Tx) error {
		var status string
		if err := tx.QueryRow(ctx, `SELECT status FROM channel_suggestions WHERE id = $1 FOR SHARE`, id).Scan(&status); err != nil {
			return notFound(err)
		}
		if status != "open" {
			return ErrVoteClosed
		}
		tag, err := tx.Exec(ctx, `
			INSERT INTO channel_votes (week, user_id, suggestion_id) VALUES ($1::date, $2, $3) ON CONFLICT DO NOTHING`, wk, user, id)
		if err != nil {
			return err
		}
		res.Voted = true
		if tag.RowsAffected() == 0 { // already voted: report the current state
			if err := tx.QueryRow(ctx, `
				SELECT COALESCE((SELECT votes FROM channel_vote_tallies WHERE week = $1::date AND suggestion_id = $3), 0),
				       COALESCE((SELECT used FROM channel_vote_quota WHERE week = $1::date AND user_id = $2), 0)`,
				wk, user, id).Scan(&res.Votes, &res.VotesLeft); err != nil {
				return err
			}
			res.VotesLeft = max(limit-res.VotesLeft, 0)
			return nil
		}
		var used int
		if err := tx.QueryRow(ctx, `
			INSERT INTO channel_vote_quota (week, user_id, used) VALUES ($1::date, $2, 1)
			ON CONFLICT (week, user_id) DO UPDATE SET used = channel_vote_quota.used + 1
			RETURNING used`, wk, user).Scan(&used); err != nil {
			return err
		}
		if used > limit {
			return ErrVoteLimit // rolls the vote back
		}
		res.VotesLeft = limit - used
		return tx.QueryRow(ctx, `
			INSERT INTO channel_vote_tallies (week, suggestion_id, votes) VALUES ($1::date, $2, 1)
			ON CONFLICT (week, suggestion_id) DO UPDATE SET votes = channel_vote_tallies.votes + 1
			RETURNING votes`, wk, id).Scan(&res.Votes)
	})
	return res, err
}

// UnvoteChannel takes back user's vote for a suggestion in week (a no-op when there is
// none). The vote is given back to the learner's weekly allowance.
func (s *Store) UnvoteChannel(ctx context.Context, week time.Time, user uuid.UUID, id int64, limit int) (VoteResult, error) {
	wk := weekKey(week)
	var res VoteResult
	err := s.Tx(ctx, func(tx pgx.Tx) error {
		tag, err := tx.Exec(ctx, `DELETE FROM channel_votes WHERE week = $1::date AND user_id = $2 AND suggestion_id = $3`, wk, user, id)
		if err != nil {
			return err
		}
		if tag.RowsAffected() == 1 {
			if _, err := tx.Exec(ctx, `
				UPDATE channel_vote_quota SET used = GREATEST(used - 1, 0) WHERE week = $1::date AND user_id = $2`, wk, user); err != nil {
				return err
			}
			if _, err := tx.Exec(ctx, `
				UPDATE channel_vote_tallies SET votes = GREATEST(votes - 1, 0) WHERE week = $1::date AND suggestion_id = $2`, wk, id); err != nil {
				return err
			}
		}
		var used int
		if err := tx.QueryRow(ctx, `
			SELECT COALESCE((SELECT votes FROM channel_vote_tallies WHERE week = $1::date AND suggestion_id = $3), 0),
			       COALESCE((SELECT used FROM channel_vote_quota WHERE week = $1::date AND user_id = $2), 0)`,
			wk, user, id).Scan(&res.Votes, &used); err != nil {
			return err
		}
		res.VotesLeft = max(limit-used, 0)
		return nil
	})
	return res, err
}

// VoteBoard is the shared part of the vote screen (the same for every learner).
type VoteBoard struct {
	Candidates []ChannelSuggestion `json:"candidates"`
	TotalVotes int                 `json:"total_votes"`
}

// ChannelVoteBoard returns up to limit open suggestions for week: the most voted
// first (tally index), then the newest ones nobody voted for yet. No query counts votes.
func (s *Store) ChannelVoteBoard(ctx context.Context, week time.Time, limit int) (VoteBoard, error) {
	wk := weekKey(week)
	b := VoteBoard{Candidates: []ChannelSuggestion{}}
	rows, err := s.Pool.Query(ctx, `
		SELECT `+suggestionCols+`, t.votes
		FROM channel_vote_tallies t JOIN channel_suggestions s ON s.id = t.suggestion_id AND s.status = 'open'
		WHERE t.week = $1::date AND t.votes > 0
		ORDER BY t.votes DESC, t.suggestion_id
		LIMIT $2`, wk, limit)
	if err != nil {
		return b, err
	}
	seen := map[int64]bool{}
	for rows.Next() {
		var votes int
		c, err := scanSuggestion(rows, &votes)
		if err != nil {
			rows.Close()
			return b, err
		}
		c.Votes = votes
		b.Candidates = append(b.Candidates, c)
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return b, err
	}
	for _, c := range b.Candidates {
		seen[c.ID] = true
	}
	if n := limit - len(b.Candidates); n > 0 {
		rows, err := s.Pool.Query(ctx, `
			SELECT `+suggestionCols+` FROM channel_suggestions s
			WHERE s.status = 'open'
			  AND NOT EXISTS (SELECT 1 FROM channel_vote_tallies t WHERE t.week = $1::date AND t.suggestion_id = s.id AND t.votes > 0)
			ORDER BY s.created_at DESC, s.id DESC
			LIMIT $2`, wk, n)
		if err != nil {
			return b, err
		}
		for rows.Next() {
			c, err := scanSuggestion(rows)
			if err != nil {
				rows.Close()
				return b, err
			}
			if !seen[c.ID] {
				b.Candidates = append(b.Candidates, c)
			}
		}
		rows.Close()
		if err := rows.Err(); err != nil {
			return b, err
		}
	}
	err = s.Pool.QueryRow(ctx, `SELECT COALESCE(sum(votes), 0) FROM channel_vote_tallies WHERE week = $1::date`, wk).Scan(&b.TotalVotes)
	return b, err
}

func (s *Store) fillVotes(ctx context.Context, wk string, cs []ChannelSuggestion) error {
	if len(cs) == 0 {
		return nil
	}
	ids := make([]int64, len(cs))
	for i, c := range cs {
		ids[i] = c.ID
	}
	rows, err := s.Pool.Query(ctx, `
		SELECT suggestion_id, votes FROM channel_vote_tallies WHERE week = $1::date AND suggestion_id = ANY($2)`, wk, ids)
	if err != nil {
		return err
	}
	defer rows.Close()
	votes := map[int64]int{}
	for rows.Next() {
		var id int64
		var v int
		if err := rows.Scan(&id, &v); err != nil {
			return err
		}
		votes[id] = v
	}
	for i := range cs {
		cs[i].Votes = votes[cs[i].ID]
	}
	return rows.Err()
}

// MyChannelVotes returns the suggestions user voted for in week and the votes they used.
func (s *Store) MyChannelVotes(ctx context.Context, week time.Time, user uuid.UUID) ([]ChannelSuggestion, int, error) {
	wk := weekKey(week)
	rows, err := s.Pool.Query(ctx, `
		SELECT `+suggestionCols+` FROM channel_votes v JOIN channel_suggestions s ON s.id = v.suggestion_id
		WHERE v.week = $1::date AND v.user_id = $2 ORDER BY v.created_at`, wk, user)
	if err != nil {
		return nil, 0, err
	}
	out := []ChannelSuggestion{}
	for rows.Next() {
		c, err := scanSuggestion(rows)
		if err != nil {
			rows.Close()
			return nil, 0, err
		}
		c.Voted = true
		out = append(out, c)
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return nil, 0, err
	}
	if err := s.fillVotes(ctx, wk, out); err != nil {
		return nil, 0, err
	}
	var used int
	err = s.Pool.QueryRow(ctx, `SELECT COALESCE((SELECT used FROM channel_vote_quota WHERE week = $1::date AND user_id = $2), 0)`, wk, user).Scan(&used)
	return out, used, err
}

// MyChannelSuggestions returns user's latest suggestions that are not open for votes
// (waiting for review, or rejected), newest first.
func (s *Store) MyChannelSuggestions(ctx context.Context, user uuid.UUID, limit int) ([]ChannelSuggestion, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT `+suggestionCols+` FROM channel_suggestions s
		WHERE s.suggested_by = $1 AND s.status IN ('pending_review', 'rejected') AND s.created_at > now() - interval '60 days'
		ORDER BY s.created_at DESC LIMIT $2`, user, limit)
	if err != nil {
		return nil, err
	}
	return collectSuggestions(rows)
}

func collectSuggestions(rows pgx.Rows) ([]ChannelSuggestion, error) {
	defer rows.Close()
	out := []ChannelSuggestion{}
	for rows.Next() {
		c, err := scanSuggestion(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, c)
	}
	return out, rows.Err()
}

// ChannelVoteWinners lists the latest winners ("Added to Solo Tube").
func (s *Store) ChannelVoteWinners(ctx context.Context, limit int) ([]ChannelSuggestion, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT `+suggestionCols+` FROM channel_suggestions s WHERE s.status = 'won' ORDER BY s.decided_at DESC, s.id DESC LIMIT $1`, limit)
	if err != nil {
		return nil, err
	}
	return collectSuggestions(rows)
}

// PendingChannelSuggestions lists suggestions waiting for an admin, oldest first.
func (s *Store) PendingChannelSuggestions(ctx context.Context, limit int) ([]ChannelSuggestion, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT `+suggestionCols+` FROM channel_suggestions s WHERE s.status = 'pending_review' ORDER BY s.created_at LIMIT $1`, limit)
	if err != nil {
		return nil, err
	}
	return collectSuggestions(rows)
}

// ResolvedChannel is what an admin (or the YouTube lookup) knows about a suggestion.
type ResolvedChannel struct {
	ChannelID, Handle, Title, Thumb string
	Subscribers                     int64
	TopicID                         *int16
	LevelLabel                      string
}

// ApproveChannelSuggestion opens a pending suggestion for votes with its resolved
// channel. Fails with a unique violation when that channel was already suggested.
func (s *Store) ApproveChannelSuggestion(ctx context.Context, id int64, r ResolvedChannel) error {
	tag, err := s.Pool.Exec(ctx, `
		UPDATE channel_suggestions SET status = 'open', status_reason = '', ref = 'id:' || $2,
			channel_id = $2, handle = $3, title = $4, thumbnail_url = $5, subscribers = $6,
			topic_id = COALESCE($7, topic_id), level_label = COALESCE(NULLIF($8, ''), level_label), decided_at = now()
		WHERE id = $1 AND status IN ('pending_review', 'rejected', 'open')`,
		id, r.ChannelID, r.Handle, r.Title, r.Thumb, r.Subscribers, r.TopicID, r.LevelLabel)
	if err == nil && tag.RowsAffected() == 0 {
		return ErrNotFound
	}
	return err
}

// RejectChannelSuggestion closes a suggestion with a reason the suggester sees.
func (s *Store) RejectChannelSuggestion(ctx context.Context, id int64, reason string) error {
	tag, err := s.Pool.Exec(ctx, `
		UPDATE channel_suggestions SET status = 'rejected', status_reason = $2, decided_at = now()
		WHERE id = $1 AND status <> 'won'`, id, reason)
	if err == nil && tag.RowsAffected() == 0 {
		return ErrNotFound
	}
	return err
}

// TopChannelSuggestion returns week's most voted open suggestion (ties: the earlier
// suggestion).
func (s *Store) TopChannelSuggestion(ctx context.Context, week time.Time) (ChannelSuggestion, error) {
	var votes int
	c, err := scanSuggestion(s.Pool.QueryRow(ctx, `
		SELECT `+suggestionCols+`, t.votes
		FROM channel_vote_tallies t JOIN channel_suggestions s ON s.id = t.suggestion_id AND s.status = 'open'
		WHERE t.week = $1::date AND t.votes > 0
		ORDER BY t.votes DESC, s.created_at, s.id LIMIT 1`, weekKey(week)), &votes)
	c.Votes = votes
	return c, notFound(err)
}

// MarkChannelVoteWinner records a suggestion as week's winner. The channel id must be
// known (approve the suggestion first).
func (s *Store) MarkChannelVoteWinner(ctx context.Context, id int64, week time.Time) (ChannelSuggestion, error) {
	c, err := scanSuggestion(s.Pool.QueryRow(ctx, `
		UPDATE channel_suggestions s SET status = 'won', won_week = $2::date, decided_at = now()
		WHERE s.id = $1 AND s.status = 'open' AND s.channel_id IS NOT NULL
		RETURNING `+suggestionCols, id, weekKey(week)))
	if errors.Is(err, pgx.ErrNoRows) {
		cur, gerr := s.GetChannelSuggestion(ctx, id)
		if gerr != nil {
			return c, gerr
		}
		return c, fmt.Errorf("suggestion %d is %s (channel id %v): %w", id, cur.Status, cur.ChannelID != nil, ErrVoteClosed)
	}
	return c, err
}
