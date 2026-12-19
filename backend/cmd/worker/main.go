// Command worker runs pipeline tasks (crawl, subtitle processing) and periodic jobs.
package main

import (
	"context"
	"fmt"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/hibiken/asynq"

	"github.com/solotubeapp/solo-tube/backend/internal/app"
	"github.com/solotubeapp/solo-tube/backend/internal/growth"
	"github.com/solotubeapp/solo-tube/backend/internal/notify"
	"github.com/solotubeapp/solo-tube/backend/internal/pipeline"
)

// exit is os.Exit; tests replace it.
var exit = os.Exit

func main() { exit(start(context.Background())) }

// start runs until SIGINT/SIGTERM (or parent ends) and returns the exit code.
func start(parent context.Context) int {
	ctx, stop := signal.NotifyContext(parent, syscall.SIGINT, syscall.SIGTERM)
	defer stop()
	if err := run(ctx); err != nil {
		app.NewLogger("worker").Error("worker stopped", "err", err)
		return 1
	}
	return 0
}

// openDeps opens the shared dependencies (a variable so tests can wrap it).
var openDeps = app.Open

// taskServer and scheduler are the parts of asynq.Server and asynq.Scheduler the worker
// uses, so tests can make them fail.
type taskServer interface {
	Run(asynq.Handler) error
	Shutdown()
}

type scheduler interface {
	Register(cronspec string, task *asynq.Task, opts ...asynq.Option) (string, error)
	Run() error
	Shutdown()
}

var (
	newServer    = func(r asynq.RedisConnOpt, c asynq.Config) taskServer { return asynq.NewServer(r, c) }
	newScheduler = func(r asynq.RedisConnOpt, o *asynq.SchedulerOpts) scheduler { return asynq.NewScheduler(r, o) }
)

// run processes tasks and schedules the periodic jobs until ctx is cancelled (nil) or
// the worker or scheduler fails (the error).
func run(ctx context.Context) error {
	d, err := openDeps(ctx, "worker", os.Getenv("MIGRATE_ON_START") != "false")
	if err != nil {
		return fmt.Errorf("startup: %w", err)
	}
	defer d.Close()
	log := d.Log

	srv := newServer(d.RedisOpt, asynq.Config{
		Concurrency:     4,
		Queues:          map[string]int{pipeline.QueueCritical: 6, pipeline.QueueDefault: 3, pipeline.QueueLow: 1},
		RetryDelayFunc:  retryDelay,
		ShutdownTimeout: 60 * time.Second,
		Logger:          asynqLogger{log: log},
	})
	mux, err := newMux(ctx, d)
	if err != nil {
		return err
	}

	// Periodic jobs. Unique() keeps several worker replicas from scheduling the same run twice.
	sched := newScheduler(d.RedisOpt, &asynq.SchedulerOpts{Location: time.UTC})
	for _, p := range periodicJobs() {
		if _, err := sched.Register(p.spec, asynq.NewTask(p.task, nil), p.opts...); err != nil {
			return fmt.Errorf("register periodic task %s: %w", p.task, err)
		}
	}
	failed := make(chan error, 2)
	go func() {
		if err := sched.Run(); err != nil {
			failed <- fmt.Errorf("scheduler: %w", err)
		}
	}()
	go func() {
		if err := srv.Run(mux); err != nil {
			failed <- fmt.Errorf("worker: %w", err)
		}
	}()
	log.Info("worker started")
	select {
	case err = <-failed:
	case <-ctx.Done():
	}
	sched.Shutdown()
	srv.Shutdown()
	log.Info("stopped")
	return err
}

// newMux registers every task handler: the pipeline, notifications (with the push
// sender the configuration asks for) and the link-click flush.
func newMux(ctx context.Context, d *app.Deps) (*asynq.ServeMux, error) {
	log := d.Log
	mux := asynq.NewServeMux()
	d.Pipeline.Register(mux)
	d.Pipeline.RegisterCatalogUpkeep(mux)

	// New-video notifications: FCM when credentials are configured, else log only in
	// dev; without a sender notifications still reach the in-app inbox.
	switch {
	case d.Cfg.PushEnabled:
		fcm, err := notify.NewFCM(ctx, d.Cfg.FirebaseProjectID)
		if err != nil {
			return nil, fmt.Errorf("fcm: %w", err)
		}
		d.Notify.Sender = fcm
	case d.Cfg.Env == "dev":
		d.Notify.Sender = notify.LogSender{Log: log}
	default:
		log.Warn("PUSH_ENABLED is off: new-video notifications go to the inbox only")
	}
	d.Notify.Register(mux)

	// Share and invite link opens (wave 3): counted in Redis, added to Postgres in batches.
	clicks := &growth.Clicks{Redis: d.Redis, Store: d.Store}
	mux.HandleFunc(growth.TaskFlushClicks, func(ctx context.Context, _ *asynq.Task) error { return clicks.Flush(ctx) })
	return mux, nil
}

// retryDelay backs failed tasks off exponentially: 2m, 4m, 8m ... at most 1h.
func retryDelay(n int, _ error, _ *asynq.Task) time.Duration {
	return time.Duration(min(1<<n, 60)) * time.Minute
}

type periodicJob struct {
	spec, task string
	opts       []asynq.Option
}

// periodicJobs is the worker's schedule, all on the low queue.
func periodicJobs() []periodicJob {
	var jobs []periodicJob
	for _, p := range []struct {
		spec, task string
		unique     time.Duration
	}{
		{"*/5 * * * *", pipeline.TaskSweep, 4 * time.Minute},
		{"*/15 * * * *", pipeline.TaskTrending, 14 * time.Minute},
		{"0 */6 * * *", pipeline.TaskCrawlAll, 5 * time.Hour},
		{"0 20 * * *", pipeline.TaskNightly, 23 * time.Hour}, // 03:00 Vietnam time
		{"17 * * * *", pipeline.TaskRefreshMetadata, 50 * time.Minute},
		// Resumable DB upkeep (partition indexes, search backfill): a no-op once done.
		{"41 * * * *", pipeline.TaskDBMaintenance, 55 * time.Minute},
		{"* * * * *", growth.TaskFlushClicks, 50 * time.Second},
	} {
		opts := []asynq.Option{asynq.Queue(pipeline.QueueLow), asynq.Unique(p.unique)}
		if p.task == pipeline.TaskDBMaintenance {
			opts = append(opts, asynq.Timeout(pipeline.MaintenanceBudget+10*time.Minute), asynq.MaxRetry(2))
		}
		jobs = append(jobs, periodicJob{p.spec, p.task, opts})
	}
	// Notification jobs time out before their uniqueness window ends, so runs never overlap.
	for _, p := range notify.Periodic() {
		jobs = append(jobs, periodicJob{p.Spec, p.Task, []asynq.Option{asynq.Queue(pipeline.QueueLow), asynq.Unique(p.Unique),
			asynq.Timeout(notify.TaskTimeout)}})
	}
	return jobs
}

type asynqLogger struct {
	log interface {
		Info(string, ...any)
		Warn(string, ...any)
		Error(string, ...any)
		Debug(string, ...any)
	}
}

func (l asynqLogger) Debug(args ...any) { l.log.Debug("asynq", "msg", args) }
func (l asynqLogger) Info(args ...any)  { l.log.Info("asynq", "msg", args) }
func (l asynqLogger) Warn(args ...any)  { l.log.Warn("asynq", "msg", args) }
func (l asynqLogger) Error(args ...any) { l.log.Error("asynq", "msg", args) }
func (l asynqLogger) Fatal(args ...any) { l.log.Error("asynq fatal", "msg", args); exit(1) }
