package store

import (
	"context"
	"encoding/json"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

// Event is one behaviour log row (plan: "Bảng events").
type Event struct {
	EventID     uuid.UUID       `json:"event_id"`
	UserID      *uuid.UUID      `json:"-"`
	AnonID      string          `json:"anon_id,omitempty"`
	SessionID   *uuid.UUID      `json:"session_id,omitempty"`
	EventType   string          `json:"type"`
	VideoID     *string         `json:"video_id,omitempty"`
	ChannelID   *string         `json:"channel_id,omitempty"`
	RequestID   *uuid.UUID      `json:"request_id,omitempty"`
	Rank        *int            `json:"rank,omitempty"`
	Surface     *string         `json:"surface,omitempty"`
	PositionSec *float32        `json:"position_sec,omitempty"`
	ClientTS    *time.Time      `json:"client_ts,omitempty"`
	Platform    string          `json:"-"`
	AppVersion  string          `json:"-"`
	Props       json.RawMessage `json:"props,omitempty"`
}

// InsertEvents appends a batch with COPY (fast path for high volume). Duplicate event ids
// are filtered by the caller (Redis) before reaching here.
func (s *Store) InsertEvents(ctx context.Context, evs []Event) (int64, error) {
	if len(evs) == 0 {
		return 0, nil
	}
	now := time.Now().UTC()
	rows := make([][]any, len(evs))
	for i, e := range evs {
		props := e.Props
		if len(props) == 0 {
			props = json.RawMessage(`{}`)
		}
		var anon *string
		if e.AnonID != "" {
			anon = &e.AnonID
		}
		rows[i] = []any{e.EventID, e.UserID, anon, e.SessionID, e.EventType, e.VideoID, e.ChannelID, e.RequestID,
			e.Rank, e.Surface, e.PositionSec, e.ClientTS, now, e.Platform, e.AppVersion, props}
	}
	return s.Pool.CopyFrom(ctx, pgx.Identifier{"events"},
		[]string{"event_id", "user_id", "anon_id", "session_id", "event_type", "video_id", "channel_id", "request_id",
			"rank", "surface", "position_sec", "client_ts", "server_ts", "platform", "app_version", "props"},
		pgx.CopyFromRows(rows))
}

// EnsureEventPartitions creates monthly partitions ahead of time.
func (s *Store) EnsureEventPartitions(ctx context.Context, monthsAhead int) error {
	_, err := s.Pool.Exec(ctx, `SELECT ensure_event_partitions($1)`, monthsAhead)
	return err
}
