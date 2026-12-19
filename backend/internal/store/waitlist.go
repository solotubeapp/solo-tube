package store

import "context"

// JoinLaunchWaitlist records a "notify me at launch" signup. The email must already
// be normalised (auth.NormalizeEmail). Signing up twice is not an error: the row keeps
// its first created_at and takes the latest locale and source.
func (s *Store) JoinLaunchWaitlist(ctx context.Context, email, locale, source string) error {
	_, err := s.Pool.Exec(ctx, `
		INSERT INTO launch_waitlist (email, locale, source) VALUES ($1, $2, $3)
		ON CONFLICT (email) DO UPDATE SET locale = EXCLUDED.locale, source = EXCLUDED.source, updated_at = now()`,
		email, locale, source)
	return err
}

// LaunchWaitlistCount is the number of signups (for the launch-day email job and stats).
func (s *Store) LaunchWaitlistCount(ctx context.Context) (int, error) {
	var n int
	err := s.Pool.QueryRow(ctx, `SELECT count(*) FROM launch_waitlist`).Scan(&n)
	return n, err
}
