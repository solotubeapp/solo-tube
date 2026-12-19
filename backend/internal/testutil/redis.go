package testutil

import (
	"context"
	"errors"
	"strings"

	"github.com/redis/go-redis/v9"
)

// ErrRedisInjected is the error FailRedis makes commands return.
var ErrRedisInjected = errors.New("injected redis failure")

// RedisHook runs Fn before each Redis command (pipelines included); an error from Fn
// fails the command without sending it.
type RedisHook struct {
	Fn func(cmd redis.Cmder) error
}

// DialHook implements redis.Hook.
func (h RedisHook) DialHook(next redis.DialHook) redis.DialHook { return next }

// ProcessHook implements redis.Hook.
func (h RedisHook) ProcessHook(next redis.ProcessHook) redis.ProcessHook {
	return func(ctx context.Context, cmd redis.Cmder) error {
		if err := h.Fn(cmd); err != nil {
			cmd.SetErr(err)
			return err
		}
		return next(ctx, cmd)
	}
}

// ProcessPipelineHook implements redis.Hook: the pipeline fails if Fn fails any command.
func (h RedisHook) ProcessPipelineHook(next redis.ProcessPipelineHook) redis.ProcessPipelineHook {
	return func(ctx context.Context, cmds []redis.Cmder) error {
		for _, cmd := range cmds {
			if err := h.Fn(cmd); err != nil {
				for _, c := range cmds {
					c.SetErr(err)
				}
				return err
			}
		}
		return next(ctx, cmds)
	}
}

// FailRedis fails the commands named name (lower case; "evalsha" for scripts) whose
// first key starts with prefix, with ErrRedisInjected.
func FailRedis(name, prefix string) RedisHook {
	return RedisHook{Fn: func(cmd redis.Cmder) error {
		a, keyAt := cmd.Args(), 1
		if name == "evalsha" || name == "eval" {
			keyAt = 3
		}
		if strings.ToLower(cmd.Name()) == name && len(a) > keyAt {
			if k, ok := a[keyAt].(string); ok && strings.HasPrefix(k, prefix) {
				return ErrRedisInjected
			}
		}
		return nil
	}}
}
