package ratelimit

import (
	"context"
	"os"
	"testing"
	"time"

	"github.com/redis/go-redis/v9"
)

func testRedis(t *testing.T) *redis.Client {
	u := os.Getenv("TEST_REDIS_URL")
	if u == "" {
		t.Skip("TEST_REDIS_URL not set")
	}
	opt, err := redis.ParseURL(u)
	if err != nil {
		t.Fatal(err)
	}
	rdb := redis.NewClient(opt)
	t.Cleanup(func() { rdb.Close() })
	return rdb
}

func TestIncrSetsExpiryAtomically(t *testing.T) {
	rdb := testRedis(t)
	ctx := context.Background()
	key := "test:rl:incr"
	rdb.Del(ctx, key)
	for want := int64(1); want <= 3; want++ {
		n, err := Incr(ctx, rdb, key, time.Minute)
		if err != nil || n != want {
			t.Fatalf("Incr = %d, %v; want %d", n, err, want)
		}
	}
	if ttl := rdb.PTTL(ctx, key).Val(); ttl <= 0 || ttl > time.Minute {
		t.Fatalf("ttl = %v", ttl)
	}
	// A key left without expiry (e.g. by the old INCR-then-EXPIRE code crashing
	// between the two calls) gets one on its next use.
	rdb.Set(ctx, key, 7, 0)
	if n, err := Incr(ctx, rdb, key, time.Minute); err != nil || n != 8 {
		t.Fatalf("Incr = %d, %v", n, err)
	}
	if ttl := rdb.PTTL(ctx, key).Val(); ttl <= 0 {
		t.Fatalf("stale key not healed: ttl = %v", ttl)
	}
}

func TestDistinct(t *testing.T) {
	rdb := testRedis(t)
	ctx := context.Background()
	key := "test:rl:distinct"
	rdb.Del(ctx, key)
	for _, m := range []string{"a", "b", "a", "c"} {
		ok, err := Distinct(ctx, rdb, key, m, 3, time.Minute)
		if err != nil || !ok {
			t.Fatalf("Distinct(%s) = %v, %v", m, ok, err)
		}
	}
	if ok, _ := Distinct(ctx, rdb, key, "d", 3, time.Minute); ok {
		t.Fatal("4th distinct member accepted")
	}
	if ok, _ := Distinct(ctx, rdb, key, "b", 3, time.Minute); !ok {
		t.Fatal("known member refused")
	}
	if ttl := rdb.PTTL(ctx, key).Val(); ttl <= 0 {
		t.Fatalf("ttl = %v", ttl)
	}
}
