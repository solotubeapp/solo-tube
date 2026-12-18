// Command worker runs pipeline tasks (crawl, subtitle processing) and periodic jobs.
package main

import (
	"context"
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

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()
	d, err := app.Open(ctx, "worker", os.Getenv("MIGRATE_ON_START") != "false")
	if err != nil {
		app.NewLogger("worker").Error("startup failed", "err", err)
		os.Exit(1)
	}
	defer d.Close()
	log := d.Log

	srv := asynq.NewServer(d.RedisOpt, asynq.Config{
		Concurrency: 4,
		Queues:      map[string]int{pipeline.QueueCritical: 6, pipeline.QueueDefault: 3, pipeline.QueueLow: 1},
		RetryDelayFunc: func(n int, _ error, _ *asynq.Task) time.Duration {
			return time.Duration(min(1<<n, 60)) * time.Minute // 2m, 4m, 8m ... 1h
		},
		ShutdownTimeout: 60 * time.Second,
		Logger:          asynqLogger{log: log},
	})
	mux := asynq.NewServeMux()
	d.Pipeline.Register(mux)
	d.Pipeline.RegisterCatalogUpkeep(mux)

	// New-video notifications: FCM when credentials are configured, else log only in
	// dev; without a sender notifications still reach the in-app inbox.
	switch {
	case d.Cfg.PushEnabled:
		fcm, err := notify.NewFCM(ctx, d.Cfg.FirebaseProjectID)
		if err != nil {
			log.Error("fcm", "err", err)
			os.Exit(1)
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

	// Periodic jobs. Unique() keeps several worker replicas from scheduling the same run twice.
	sched := asynq.NewScheduler(d.RedisOpt, &asynq.SchedulerOpts{Location: time.UTC})
	periodic := []struct {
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
	}
	for _, p := range periodic {
		opts := []asynq.Option{asynq.Queue(pipeline.QueueLow), asynq.Unique(p.unique)}
		if p.task == pipeline.TaskDBMaintenance {
			opts = append(opts, asynq.Timeout(pipeline.MaintenanceBudget+10*time.Minute), asynq.MaxRetry(2))
		}
		if _, err := sched.Register(p.spec, asynq.NewTask(p.task, nil), opts...); err != nil {
			log.Error("register periodic task", "task", p.task, "err", err)
			os.Exit(1)
		}
	}
	// Notification jobs time out before their uniqueness window ends, so runs never overlap.
	for _, p := range notify.Periodic() {
		if _, err := sched.Register(p.Spec, asynq.NewTask(p.Task, nil), asynq.Queue(pipeline.QueueLow), asynq.Unique(p.Unique),
			asynq.Timeout(notify.TaskTimeout)); err != nil {
			log.Error("register periodic task", "task", p.Task, "err", err)
			os.Exit(1)
		}
	}
	go func() {
		if err := sched.Run(); err != nil {
			log.Error("scheduler", "err", err)
			stop()
		}
	}()
	go func() {
		if err := srv.Run(mux); err != nil {
			log.Error("worker", "err", err)
			stop()
		}
	}()
	log.Info("worker started")
	<-ctx.Done()
	sched.Shutdown()
	srv.Shutdown()
	log.Info("stopped")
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
func (l asynqLogger) Fatal(args ...any) { l.log.Error("asynq fatal", "msg", args); os.Exit(1) }
