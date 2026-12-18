package store

import (
	"context"
	"crypto/hmac"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
)

// SaveOTP stores (or replaces) the hashed code for an email.
func (s *Store) SaveOTP(ctx context.Context, email string, hash []byte, expires time.Time) error {
	_, err := s.Pool.Exec(ctx, `
		INSERT INTO email_otps (email, code_hash, expires_at) VALUES ($1, $2, $3)
		ON CONFLICT (email) DO UPDATE SET code_hash = EXCLUDED.code_hash, expires_at = EXCLUDED.expires_at,
			attempts = 0, created_at = now()`, email, hash, expires)
	return err
}

// CheckOTP compares a hashed code in constant time. A match or an expired/exhausted code
// deletes the row; a miss counts an attempt. Returns true on match.
func (s *Store) CheckOTP(ctx context.Context, email string, hash []byte, maxAttempts int) (bool, error) {
	var ok bool
	err := s.Tx(ctx, func(tx pgx.Tx) error {
		var h []byte
		var exp time.Time
		var attempts int
		if err := tx.QueryRow(ctx, `SELECT code_hash, expires_at, attempts FROM email_otps WHERE email = $1 FOR UPDATE`, email).
			Scan(&h, &exp, &attempts); err != nil {
			if errors.Is(err, pgx.ErrNoRows) {
				return nil
			}
			return err
		}
		if time.Now().After(exp) || attempts >= maxAttempts {
			_, err := tx.Exec(ctx, `DELETE FROM email_otps WHERE email = $1`, email)
			return err
		}
		if hmac.Equal(h, hash) {
			ok = true
			_, err := tx.Exec(ctx, `DELETE FROM email_otps WHERE email = $1`, email)
			return err
		}
		_, err := tx.Exec(ctx, `UPDATE email_otps SET attempts = attempts + 1 WHERE email = $1`, email)
		return err
	})
	return ok, err
}

// FirebaseUIDByEmail finds the Firebase user that owns an email.
func (s *Store) FirebaseUIDByEmail(ctx context.Context, email string) (string, error) {
	var uid string
	err := s.Pool.QueryRow(ctx, `SELECT firebase_uid FROM users WHERE lower(email) = $1 AND deleted_at IS NULL`, email).Scan(&uid)
	return uid, notFound(err)
}
