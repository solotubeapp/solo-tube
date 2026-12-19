package store

import (
	"context"
	"encoding/json"
	"fmt"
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
	return s.EnsureMonthlyPartitions(ctx, "events", monthsAhead)
}

// Tables partitioned by month (migration 00014): behaviour events and the served-feed log.
const (
	EventsTable      = "events"
	RecRequestsTable = "rec_requests"
)

// EnsureMonthlyPartitions creates the partitions of parent for this month and the next
// monthsAhead months (existing ones are kept).
func (s *Store) EnsureMonthlyPartitions(ctx context.Context, parent string, monthsAhead int) error {
	if parent != EventsTable && parent != RecRequestsTable {
		return fmt.Errorf("not a monthly partitioned table: %q", parent)
	}
	_, err := s.Pool.Exec(ctx, `SELECT ensure_monthly_partitions($1, $2)`, parent, monthsAhead)
	return err
}

// DropPartitionsBefore drops the partitions of parent whose whole range ends at or
// before cutoff (every row in them is older), oldest first, and returns their names.
// Each drop is its own short transaction that gives up after a few seconds if a long
// query holds the table (the next maintenance run tries again), so inserts never queue
// behind it for long. Dropping a partition is instant whatever its size, unlike DELETE.
func (s *Store) DropPartitionsBefore(ctx context.Context, parent string, cutoff time.Time) ([]string, error) {
	if parent != EventsTable && parent != RecRequestsTable {
		return nil, fmt.Errorf("not a monthly partitioned table: %q", parent)
	}
	rows, err := s.Pool.Query(ctx, `
		SELECT name FROM (
			SELECT c.relname AS name,
			       (regexp_match(pg_get_expr(c.relpartbound, c.oid), 'TO \(''([^'']+)''\)'))[1]::timestamptz AS upper
			FROM pg_inherits i JOIN pg_class c ON c.oid = i.inhrelid
			WHERE i.inhparent = $1::regclass
		) p
		WHERE upper <= $2
		ORDER BY upper`, parent, cutoff)
	if err != nil {
		return nil, err
	}
	names, err := pgx.CollectRows(rows, pgx.RowTo[string])
	if err != nil {
		return nil, err
	}
	var dropped []string
	for _, name := range names {
		err := s.Tx(ctx, func(tx pgx.Tx) error {
			if _, err := tx.Exec(ctx, `SET LOCAL lock_timeout = '5s'`); err != nil {
				return err
			}
			_, err := tx.Exec(ctx, `DROP TABLE IF EXISTS `+pgx.Identifier{name}.Sanitize())
			return err
		})
		if err != nil {
			return dropped, fmt.Errorf("drop partition %s: %w", name, err)
		}
		dropped = append(dropped, name)
	}
	return dropped, nil
}
