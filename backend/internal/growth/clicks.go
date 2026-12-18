// Package growth holds the shared pieces of invites and share links that both the
// API and the worker use: click counting (Redis, flushed to Postgres in batches).
package growth

import (
	"context"
	"errors"
	"strconv"
	"strings"
	"time"

	"github.com/redis/go-redis/v9"

	"github.com/solotubeapp/solo-tube/backend/internal/ids"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// TaskFlushClicks is the periodic job that moves click counts to Postgres.
const TaskFlushClicks = "growth:flush_clicks"

// clicksKey is a Redis hash: field "s:<link id>" or "i:<invite code>" -> clicks
// since the last flush. One HINCRBY per click; Postgres sees one UPDATE per flush.
const clicksKey = "growth:clicks"

// Clicks counts opens of share links and invite links.
type Clicks struct {
	Redis *redis.Client
	Store *store.Store
}

// Link counts an open of short link id. Best effort: a Redis error loses the count.
func (c *Clicks) Link(ctx context.Context, id string) { c.incr(ctx, "s:"+id) }

// Invite counts an open of an invite link.
func (c *Clicks) Invite(ctx context.Context, code string) { c.incr(ctx, "i:"+code) }

func (c *Clicks) incr(ctx context.Context, field string) {
	if c == nil || c.Redis == nil {
		return
	}
	ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 500*time.Millisecond)
	defer cancel()
	_ = c.Redis.HIncrBy(ctx, clicksKey, field, 1).Err()
}

// Flush moves the counted clicks to Postgres. The hash is renamed first, so clicks
// counted during the flush go to a fresh hash; counts whose database write fails are
// added back for the next run. A worker that dies mid-flush loses at most one
// minute of counts (the renamed hash expires after a day).
func (c *Clicks) Flush(ctx context.Context) error {
	batch := clicksKey + ":flush:" + ids.New().String()
	if err := c.Redis.Rename(ctx, clicksKey, batch).Err(); err != nil {
		if strings.Contains(err.Error(), "no such key") {
			return nil
		}
		return err
	}
	c.Redis.Expire(ctx, batch, 24*time.Hour)
	counts, err := c.Redis.HGetAll(ctx, batch).Result()
	if err != nil {
		return err
	}
	links, invites := map[string]int64{}, map[string]int64{}
	for field, v := range counts {
		n, err := strconv.ParseInt(v, 10, 64)
		if err != nil || n <= 0 {
			continue
		}
		if id, ok := strings.CutPrefix(field, "s:"); ok {
			links[id] = n
		} else if code, ok := strings.CutPrefix(field, "i:"); ok {
			invites[code] = n
		}
	}
	errLinks := c.apply(ctx, links, "s:", c.Store.AddLinkClicks)
	errInvites := c.apply(ctx, invites, "i:", c.Store.AddInviteClicks)
	return errors.Join(errLinks, errInvites, c.Redis.Del(ctx, batch).Err())
}

func (c *Clicks) apply(ctx context.Context, counts map[string]int64, prefix string, add func(context.Context, []string, []int64) error) error {
	if len(counts) == 0 {
		return nil
	}
	keys := make([]string, 0, len(counts))
	ns := make([]int64, 0, len(counts))
	for k, n := range counts {
		keys, ns = append(keys, k), append(ns, n)
	}
	err := add(ctx, keys, ns)
	if err == nil {
		return nil
	}
	pipe := c.Redis.Pipeline()
	for i, k := range keys {
		pipe.HIncrBy(ctx, clicksKey, prefix+k, ns[i])
	}
	_, perr := pipe.Exec(ctx)
	return errors.Join(err, perr)
}
