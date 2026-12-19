package main

import (
	"context"
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/hibiken/asynq"
	"github.com/robfig/cron/v3"

	"github.com/solotubeapp/solo-tube/backend/internal/app"
	"github.com/solotubeapp/solo-tube/backend/internal/growth"
	"github.com/solotubeapp/solo-tube/backend/internal/testutil"
)

func baseEnv(t *testing.T) {
	env := testutil.DB(t)
	for k, v := range map[string]string{
		"APP_ENV": "dev", "DATABASE_URL": env.DBURL, "REDIS_URL": env.RedisURL, "FIREBASE_PROJECT_ID": "solo-test",
		"PUSH_ENABLED": "false", "GOOGLE_APPLICATION_CREDENTIALS": "",
	} {
		t.Setenv(k, v)
	}
}

func serviceAccount(t *testing.T) string {
	k, err := rsa.GenerateKey(rand.Reader, 2048)
	testutil.Must(t, err)
	der, err := x509.MarshalPKCS8PrivateKey(k)
	testutil.Must(t, err)
	b, _ := json.Marshal(map[string]string{
		"type": "service_account", "project_id": "p", "private_key_id": "k",
		"private_key":  string(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der})),
		"client_email": "w@p.iam.gserviceaccount.com", "client_id": "1", "token_uri": "https://oauth2.googleapis.com/token",
	})
	p := filepath.Join(t.TempDir(), "sa.json")
	testutil.Must(t, os.WriteFile(p, b, 0o600))
	return p
}

// withDeps changes the opened dependencies for one test.
func withDeps(t *testing.T, change func(d *app.Deps)) {
	orig := openDeps
	t.Cleanup(func() { openDeps = orig })
	openDeps = func(ctx context.Context, name string, migrate bool) (*app.Deps, error) {
		d, err := orig(ctx, name, migrate)
		if err == nil {
			change(d)
		}
		return d, err
	}
}

// runFor runs the worker for a moment and returns what run returned.
func runFor(t *testing.T, d time.Duration) error {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), d)
	defer cancel()
	return run(ctx)
}

func TestRunStartsAndStops(t *testing.T) {
	for _, c := range []struct {
		name  string
		setup func(t *testing.T)
	}{
		{"dev log sender", func(*testing.T) {}},
		{"fcm", func(t *testing.T) {
			t.Setenv("PUSH_ENABLED", "true")
			t.Setenv("GOOGLE_APPLICATION_CREDENTIALS", serviceAccount(t))
		}},
		{"no sender outside dev", func(t *testing.T) { withDeps(t, func(d *app.Deps) { d.Cfg.Env = "prod" }) }},
	} {
		t.Run(c.name, func(t *testing.T) {
			baseEnv(t)
			c.setup(t)
			if err := runFor(t, 500*time.Millisecond); err != nil {
				t.Fatal(err)
			}
		})
	}
}

func TestRunFailures(t *testing.T) {
	baseEnv(t)
	t.Run("startup", func(t *testing.T) {
		t.Setenv("DATABASE_URL", "::bad")
		if err := runFor(t, 5*time.Second); err == nil || !strings.Contains(err.Error(), "startup") {
			t.Fatalf("got %v", err)
		}
	})
	t.Run("fcm", func(t *testing.T) {
		t.Setenv("PUSH_ENABLED", "true")
		p := filepath.Join(t.TempDir(), "bad.json")
		testutil.Must(t, os.WriteFile(p, []byte("{"), 0o600))
		t.Setenv("GOOGLE_APPLICATION_CREDENTIALS", p)
		if err := runFor(t, 5*time.Second); err == nil || !strings.Contains(err.Error(), "fcm") {
			t.Fatalf("got %v", err)
		}
	})
}

// The worker's handlers include the link-click flush.
func TestMuxFlushesClicks(t *testing.T) {
	baseEnv(t)
	d, err := app.Open(context.Background(), "worker", true)
	testutil.Must(t, err)
	defer d.Close()
	mux, err := newMux(context.Background(), d)
	testutil.Must(t, err)
	if err := mux.ProcessTask(context.Background(), asynq.NewTask(growth.TaskFlushClicks, nil)); err != nil {
		t.Fatal(err)
	}
}

func TestSchedule(t *testing.T) {
	jobs := periodicJobs()
	seen := map[string]bool{}
	parser := cron.NewParser(cron.Minute | cron.Hour | cron.Dom | cron.Month | cron.Dow)
	for _, j := range jobs {
		if _, err := parser.Parse(j.spec); err != nil {
			t.Errorf("%s: bad spec %q: %v", j.task, j.spec, err)
		}
		if seen[j.task] {
			t.Errorf("%s scheduled twice", j.task)
		}
		seen[j.task] = true
		if len(j.opts) < 2 {
			t.Errorf("%s: options %v", j.task, j.opts)
		}
	}
	if len(jobs) < 8 {
		t.Fatalf("jobs: %d", len(jobs))
	}
	if retryDelay(1, nil, nil) != 2*time.Minute || retryDelay(10, nil, nil) != time.Hour {
		t.Fatal("retry delay")
	}
}

type recLog struct{ lines []string }

func (r *recLog) Info(m string, _ ...any)  { r.lines = append(r.lines, "info "+m) }
func (r *recLog) Warn(m string, _ ...any)  { r.lines = append(r.lines, "warn "+m) }
func (r *recLog) Error(m string, _ ...any) { r.lines = append(r.lines, "error "+m) }
func (r *recLog) Debug(m string, _ ...any) { r.lines = append(r.lines, "debug "+m) }

func TestAsynqLogger(t *testing.T) {
	r := &recLog{}
	l := asynqLogger{log: r}
	l.Debug("a")
	l.Info("b")
	l.Warn("c")
	l.Error("d")
	if strings.Join(r.lines, ",") != "debug asynq,info asynq,warn asynq,error asynq" {
		t.Fatalf("lines: %v", r.lines)
	}
}
