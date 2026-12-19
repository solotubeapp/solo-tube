// Package store holds every SQL query. Handlers and pipeline steps never write SQL
// themselves, so queries can be reviewed, indexed and tuned in one place.
package store

import (
	"context"
	"errors"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
)

// ErrNotFound is returned when a row does not exist.
var ErrNotFound = errors.New("not found")

// DB is the part of a pgx connection pool the store runs its queries through. It is
// an interface so tests can wrap the pool and make any statement fail.
type DB interface {
	Exec(ctx context.Context, sql string, args ...any) (pgconn.CommandTag, error)
	Query(ctx context.Context, sql string, args ...any) (pgx.Rows, error)
	QueryRow(ctx context.Context, sql string, args ...any) pgx.Row
	SendBatch(ctx context.Context, b *pgx.Batch) pgx.BatchResults
	CopyFrom(ctx context.Context, table pgx.Identifier, columns []string, src pgx.CopyFromSource) (int64, error)
	Begin(ctx context.Context) (pgx.Tx, error)
}

// Store wraps the connection pool.
type Store struct {
	Pool *pgxpool.Pool // for callers outside the store (health checks, tests)
	db   DB            // what the store's own queries use: the pool, or a wrapper of it
}

// New returns a Store.
func New(p *pgxpool.Pool) *Store { return &Store{Pool: p, db: p} }

// WithDB returns a copy of the store whose queries go through db (a wrapper of the
// pool, in tests).
func (s *Store) WithDB(db DB) *Store {
	c := *s
	c.db = db
	return &c
}

// Tx runs fn inside a transaction, committing on success.
func (s *Store) Tx(ctx context.Context, fn func(tx pgx.Tx) error) error {
	return pgx.BeginFunc(ctx, s.db, fn)
}

func notFound(err error) error {
	if errors.Is(err, pgx.ErrNoRows) {
		return ErrNotFound
	}
	return err
}

// IsUniqueViolation reports a duplicate-key error.
func IsUniqueViolation(err error) bool {
	var pg *pgconn.PgError
	return errors.As(err, &pg) && pg.Code == "23505"
}

// IsForeignKeyViolation reports a missing referenced row.
func IsForeignKeyViolation(err error) bool {
	var pg *pgconn.PgError
	return errors.As(err, &pg) && pg.Code == "23503"
}
