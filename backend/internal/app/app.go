// Package app wires shared dependencies for the binaries (api, worker, stctl).
package app

import (
	"context"
	"fmt"
	"log/slog"
	"os"
	"time"

	"github.com/hibiken/asynq"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/redis/go-redis/v9"

	"github.com/solotubeapp/solo-tube/backend/internal/config"
	"github.com/solotubeapp/solo-tube/backend/internal/db"
	"github.com/solotubeapp/solo-tube/backend/internal/dict"
	"github.com/solotubeapp/solo-tube/backend/internal/explain"
	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/notify"
	"github.com/solotubeapp/solo-tube/backend/internal/pipeline"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/translate"
	"github.com/solotubeapp/solo-tube/backend/internal/youtube"
)

// Deps are the shared dependencies.
type Deps struct {
	Cfg      config.Config
	Log      *slog.Logger
	Pool     *pgxpool.Pool
	Store    *store.Store
	Redis    *redis.Client
	RedisOpt asynq.RedisConnOpt
	Queue    *asynq.Client
	LLM      llm.Client
	Pipeline *pipeline.Pipeline
	Dict     *dict.Service
	Explain  *explain.Service // AI explain (wave 2)
	Notify   *notify.Service  // new-video detection, fan-out and push (Sender set by the worker)
}

// NewLogger returns the JSON stdout logger used everywhere (12-factor logs).
func NewLogger(service string) *slog.Logger {
	lvl := slog.LevelInfo
	if os.Getenv("LOG_LEVEL") == "debug" {
		lvl = slog.LevelDebug
	}
	return slog.New(slog.NewJSONHandler(os.Stdout, &slog.HandlerOptions{Level: lvl})).With("service", service)
}

// Open loads config and connects to Postgres and Redis. migrate applies migrations first.
func Open(ctx context.Context, service string, migrate bool) (*Deps, error) {
	cfg, err := config.Load()
	if err != nil {
		return nil, err
	}
	log := NewLogger(service)
	if migrate {
		if err := db.Migrate(ctx, cfg.DatabaseURL); err != nil {
			return nil, fmt.Errorf("migrate: %w", err)
		}
	}
	pool, err := db.Open(ctx, cfg.DatabaseURL)
	if err != nil {
		return nil, err
	}
	ropt, err := redis.ParseURL(cfg.RedisURL)
	if err != nil {
		pool.Close()
		return nil, fmt.Errorf("parse redis url: %w", err)
	}
	rdb := redis.NewClient(ropt)
	if err := rdb.Ping(ctx).Err(); err != nil {
		pool.Close()
		return nil, fmt.Errorf("redis: %w", err)
	}
	aopt, err := asynq.ParseRedisURI(cfg.RedisURL)
	if err != nil {
		pool.Close()
		return nil, err
	}
	st := store.New(pool)
	gem := llm.NewGemini(cfg.GeminiAPIKey)
	d := &Deps{Cfg: cfg, Log: log, Pool: pool, Store: st, Redis: rdb, RedisOpt: aopt, Queue: asynq.NewClient(aopt), LLM: gem}
	d.Dict = &dict.Service{Store: st, LLM: gem, Model: cfg.DictModel, Redis: rdb}
	d.Explain = &explain.Service{Store: st, Explainer: &explain.Explainer{LLM: gem, Model: cfg.ExplainModel, Timeout: 20 * time.Second}}
	d.Pipeline = &pipeline.Pipeline{
		Cfg: cfg, Store: st, LLM: gem, YT: youtube.New(cfg.YouTubeAPIKey), Dict: d.Dict, Queue: d.Queue, Log: log,
		Translator: translate.New(gem, translate.Options{Model: cfg.TranslateModel, ReviewModel: cfg.ReviewModel}),
	}
	ncfg := notify.DefaultConfig()
	ncfg.HubURL = cfg.WebSubHub
	if cfg.PublicBaseURL != "" && cfg.WebSubSecret != "" {
		ncfg.CallbackURL = cfg.PublicBaseURL + "/webhooks/youtube/websub"
		ncfg.Secret = []byte(cfg.WebSubSecret)
	}
	d.Notify = &notify.Service{Store: st, Queue: d.Queue, Ingest: d.Pipeline, Cfg: ncfg, Log: log}
	d.Pipeline.OnReady = func(ctx context.Context, videoID string) {
		if err := d.Notify.EnqueueFanOut(ctx, videoID); err != nil {
			log.Warn("enqueue fan-out (the sweep retries)", "video", videoID, "err", err)
		}
	}
	return d, nil
}

// Close releases connections.
func (d *Deps) Close() {
	_ = d.Queue.Close()
	_ = d.Redis.Close()
	d.Pool.Close()
}
