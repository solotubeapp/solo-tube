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
	}
	for _, p := range periodic {
		if _, err := sched.Register(p.spec, asynq.NewTask(p.task, nil), asynq.Queue(pipeline.QueueLow), asynq.Unique(p.unique)); err != nil {
			log.Error("register periodic task", "task", p.task, "err", err)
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
