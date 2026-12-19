package db

import (
	"context"
	"errors"
	"net/url"
	"os"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

func TestOpenAndMigrateErrors(t *testing.T) {
	ctx := context.Background()
	for _, f := range []func(context.Context, string) error{
		func(ctx context.Context, u string) error { _, err := Open(ctx, u); return err },
		Migrate,
	} {
		if err := f(ctx, "postgres://%zz"); err == nil || !strings.Contains(err.Error(), "parse database url") {
			t.Errorf("bad url: %v", err)
		}
	}
	boom := errors.New("boom")
	newPool = func(context.Context, *pgxpool.Config) (*pgxpool.Pool, error) { return nil, boom }
	if _, err := Open(ctx, "postgres://localhost/x"); !errors.Is(err, boom) || !strings.Contains(err.Error(), "open pool") {
		t.Errorf("open: %v", err)
	}
	if err := Migrate(ctx, "postgres://localhost/x"); !errors.Is(err, boom) || !strings.Contains(err.Error(), "open migration pool") {
		t.Errorf("migrate: %v", err)
	}
	newPool = pgxpool.NewWithConfig
	setDialect = func(string) error { return boom }
	defer func() { setDialect = setDialectDefault }()
	if err := Migrate(ctx, "postgres://localhost/x"); !errors.Is(err, boom) {
		t.Errorf("dialect: %v", err)
	}
}

var setDialectDefault = setDialect

// Migrate waits for the advisory lock another replica holds; a lock wait that times
// out is reported as such.
func TestMigrateLockTimeout(t *testing.T) {
	base := os.Getenv("TEST_DATABASE_URL")
	if base == "" {
		t.Skip("TEST_DATABASE_URL not set")
	}
	ctx := context.Background()
	holder, err := pgx.Connect(ctx, base)
	if err != nil {
		t.Fatal(err)
	}
	defer holder.Close(ctx)
	if _, err := holder.Exec(ctx, "SELECT pg_advisory_lock(7320581114)"); err != nil {
		t.Fatal(err)
	}
	defer holder.Exec(ctx, "SELECT pg_advisory_unlock(7320581114)") //nolint:errcheck
	u, err := url.Parse(base)
	if err != nil {
		t.Fatal(err)
	}
	q := u.Query()
	q.Set("statement_timeout", "200")
	u.RawQuery = q.Encode()
	if err := Migrate(ctx, u.String()); err == nil || !strings.Contains(err.Error(), "migration lock") {
		t.Fatalf("lock wait: %v", err)
	}

	pool, err := Open(ctx, base)
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	sqldb := SQL(pool)
	defer sqldb.Close()
	var one int
	if err := sqldb.QueryRowContext(ctx, "SELECT 1").Scan(&one); err != nil || one != 1 {
		t.Fatal(one, err)
	}
}

func TestUnreachableServer(t *testing.T) {
	ctx := context.Background()
	const down = "postgres://u@127.0.0.1:1/x?connect_timeout=2"
	if _, err := Open(ctx, down); err == nil || !strings.Contains(err.Error(), "ping database") {
		t.Errorf("open: %v", err)
	}
	if err := Migrate(ctx, down); err == nil {
		t.Error("migrate on a server that is down succeeded")
	}
}
