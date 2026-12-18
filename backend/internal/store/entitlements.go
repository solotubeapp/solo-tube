package store

import (
	"context"
	"time"

	"github.com/google/uuid"
)

// IsPremium reports whether the user has an active Premium period at now.
func (s *Store) IsPremium(ctx context.Context, userID uuid.UUID, now time.Time) (bool, error) {
	var until *time.Time
	err := s.Pool.QueryRow(ctx, `SELECT premium_until FROM users WHERE id = $1 AND deleted_at IS NULL`, userID).Scan(&until)
	if err != nil {
		return false, notFound(err)
	}
	return until != nil && until.After(now), nil
}
