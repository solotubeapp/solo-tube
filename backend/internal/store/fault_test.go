package store_test

import (
	"context"
	"errors"
	"strings"
	"sync"
	"testing"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/testutil"
)

// Fault injection below the store: a wrapper of the pool (and of the transactions it
// begins) that makes the n-th statement fail, so every error branch between two
// statements of a method can be reached on a real database.

var errInjected = errors.New("injected statement failure")

type faultMode int

const (
	failStatement faultMode = iota // the statement itself fails
	failScan                       // a query's first Scan fails
	failRowsErr                    // a query's rows end at once with an error
)

func (m faultMode) String() string {
	return [...]string{"statement", "scan", "rows.Err"}[m]
}

type fault struct {
	mu    sync.Mutex
	at    int // 1-based statement number to fail; 0 = none
	mode  faultMode
	n     int
	hit   bool
	kinds []string
	sqls  []string
	hook  func(sql string) // runs before every statement (to stage a concurrent change)
}

// next counts a statement and reports whether it is the one to fail.
func (f *fault) next(kind, sql string) bool {
	if f.hook != nil {
		f.hook(sql)
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	f.n++
	f.kinds = append(f.kinds, kind)
	f.sqls = append(f.sqls, strings.Join(strings.Fields(sql), " "))
	return f.n == f.at
}

func (f *fault) mark() {
	f.mu.Lock()
	f.hit = true
	f.mu.Unlock()
}

type faultDB struct {
	store.DB
	f *fault
}

func (d faultDB) Begin(ctx context.Context) (pgx.Tx, error) {
	if d.f.next("begin", "BEGIN") {
		d.f.mark()
		return nil, errInjected
	}
	tx, err := d.DB.Begin(ctx)
	if err != nil {
		return nil, err
	}
	return faultTx{Tx: tx, f: d.f}, nil
}

func (d faultDB) Exec(ctx context.Context, sql string, args ...any) (pgconn.CommandTag, error) {
	return execOn(d.DB.Exec, d.f, ctx, sql, args)
}

func (d faultDB) Query(ctx context.Context, sql string, args ...any) (pgx.Rows, error) {
	return queryOn(d.DB.Query, d.f, ctx, sql, args)
}

func (d faultDB) QueryRow(ctx context.Context, sql string, args ...any) pgx.Row {
	return rowOn(d.DB.QueryRow, d.f, ctx, sql, args)
}

func (d faultDB) SendBatch(ctx context.Context, b *pgx.Batch) pgx.BatchResults {
	return batchOn(d.DB.SendBatch, d.f, ctx, b)
}

func (d faultDB) CopyFrom(ctx context.Context, table pgx.Identifier, cols []string, src pgx.CopyFromSource) (int64, error) {
	return copyOn(d.DB.CopyFrom, d.f, ctx, table, cols, src)
}

type faultTx struct {
	pgx.Tx
	f *fault
}

func (t faultTx) Exec(ctx context.Context, sql string, args ...any) (pgconn.CommandTag, error) {
	return execOn(t.Tx.Exec, t.f, ctx, sql, args)
}

func (t faultTx) Query(ctx context.Context, sql string, args ...any) (pgx.Rows, error) {
	return queryOn(t.Tx.Query, t.f, ctx, sql, args)
}

func (t faultTx) QueryRow(ctx context.Context, sql string, args ...any) pgx.Row {
	return rowOn(t.Tx.QueryRow, t.f, ctx, sql, args)
}

func (t faultTx) SendBatch(ctx context.Context, b *pgx.Batch) pgx.BatchResults {
	return batchOn(t.Tx.SendBatch, t.f, ctx, b)
}

func (t faultTx) CopyFrom(ctx context.Context, table pgx.Identifier, cols []string, src pgx.CopyFromSource) (int64, error) {
	return copyOn(t.Tx.CopyFrom, t.f, ctx, table, cols, src)
}

func execOn(exec func(context.Context, string, ...any) (pgconn.CommandTag, error), f *fault, ctx context.Context, sql string, args []any) (pgconn.CommandTag, error) {
	if f.next("exec", sql) {
		f.mark()
		return pgconn.CommandTag{}, errInjected
	}
	return exec(ctx, sql, args...)
}

func queryOn(query func(context.Context, string, ...any) (pgx.Rows, error), f *fault, ctx context.Context, sql string, args []any) (pgx.Rows, error) {
	fail := f.next("query", sql)
	if fail && f.mode == failStatement {
		f.mark()
		return nil, errInjected
	}
	rows, err := query(ctx, sql, args...)
	if err != nil || !fail {
		return rows, err
	}
	return &faultRows{Rows: rows, f: f}, nil
}

func rowOn(row func(context.Context, string, ...any) pgx.Row, f *fault, ctx context.Context, sql string, args []any) pgx.Row {
	if f.next("row", sql) {
		f.mark()
		return errRow{}
	}
	return row(ctx, sql, args...)
}

func batchOn(send func(context.Context, *pgx.Batch) pgx.BatchResults, f *fault, ctx context.Context, b *pgx.Batch) pgx.BatchResults {
	if f.next("batch", "BATCH") {
		f.mark()
		return errBatch{}
	}
	return send(ctx, b)
}

func copyOn(cp func(context.Context, pgx.Identifier, []string, pgx.CopyFromSource) (int64, error), f *fault, ctx context.Context, table pgx.Identifier, cols []string, src pgx.CopyFromSource) (int64, error) {
	if f.next("copy", "COPY "+table.Sanitize()) {
		f.mark()
		return 0, errInjected
	}
	return cp(ctx, table, cols, src)
}

type errRow struct{}

func (errRow) Scan(...any) error { return errInjected }

type errBatch struct{ pgx.BatchResults }

func (errBatch) Exec() (pgconn.CommandTag, error) { return pgconn.CommandTag{}, errInjected }
func (errBatch) Query() (pgx.Rows, error)         { return nil, errInjected }
func (errBatch) QueryRow() pgx.Row                { return errRow{} }
func (errBatch) Close() error                     { return errInjected }

// faultRows fails the first Scan (failScan) or ends at once with an error (failRowsErr).
type faultRows struct {
	pgx.Rows
	f    *fault
	done bool
}

func (r *faultRows) Next() bool {
	if r.f.mode == failRowsErr {
		r.Rows.Close()
		r.done = true
		r.f.mark()
		return false
	}
	return r.Rows.Next()
}

func (r *faultRows) Scan(dest ...any) error {
	r.f.mark()
	return errInjected
}

func (r *faultRows) Err() error {
	if r.done || r.f.mode == failScan && r.f.hit {
		return errInjected
	}
	return r.Rows.Err()
}

// eachFailure runs call once per statement it issues, failing that statement (and, for
// queries, also its first Scan and its iteration), and checks that every injected
// failure comes back as an error. The last run fails nothing and must succeed.
// swallowed lists statement numbers whose failure the method deliberately ignores.
func eachFailure(t *testing.T, env *testutil.Env, call func(st *store.Store) error, swallowed ...int) {
	t.Helper()
	eachFailureHook(t, env, nil, call, swallowed...)
}

// eachFailureHook is eachFailure with a hook run before every statement.
func eachFailureHook(t *testing.T, env *testutil.Env, hook func(sql string), call func(st *store.Store) error, swallowed ...int) {
	t.Helper()
	ignore := map[int]bool{}
	for _, n := range swallowed {
		ignore[n] = true
	}
	for at := 1; ; at++ {
		var kind string
		for mode := failStatement; mode <= failRowsErr; mode++ {
			if mode != failStatement && kind != "query" {
				break
			}
			f := &fault{at: at, mode: mode, hook: hook}
			err := call(env.Store.WithDB(faultDB{DB: env.Pool, f: f}))
			if n := env.Pool.Stat().AcquiredConns(); n != 0 {
				t.Fatalf("statement %d (%s) failure leaked %d pool connection(s): rows not closed on an early return", at, mode, n)
			}
			if f.n < at {
				if err != nil {
					t.Fatalf("clean run (%d statements) failed: %v\nstatements: %q", f.n, err, f.sqls)
				}
				return
			}
			kind = f.kinds[at-1]
			switch {
			case !f.hit:
			case ignore[at]:
				if err != nil {
					t.Errorf("statement %d (%s) failure was meant to be ignored, got %v", at, mode, err)
				}
			case err == nil:
				t.Errorf("statement %d (%s, %s) failed but the call succeeded: %s", at, mode, kind, f.sqls[at-1])
			case !errors.Is(err, errInjected) && !strings.Contains(err.Error(), errInjected.Error()):
				t.Errorf("statement %d (%s): unrelated error %v", at, mode, err)
			}
		}
	}
}
