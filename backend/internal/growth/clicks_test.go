package growth

import (
	"context"
	"errors"
	"testing"

	"github.com/redis/go-redis/v9"

	"github.com/solotubeapp/solo-tube/backend/internal/testutil"
)

var bg = context.Background()

func setup(t *testing.T) (*testutil.Env, *Clicks) {
	env := testutil.DB(t)
	env.Exec(`INSERT INTO users (id, firebase_uid, is_anonymous) VALUES ('00000000-0000-0000-0000-0000000000a1', 'fb-a1', false)`)
	env.Exec(`INSERT INTO referral_codes (user_id, code) VALUES ('00000000-0000-0000-0000-0000000000a1', 'ABCD1234')`)
	env.Exec(`INSERT INTO short_links (id, kind, target, target_key) VALUES ('Link0001', 'video', '{}', 'v')`)
	return env, &Clicks{Redis: env.Redis, Store: env.Store}
}

func clicks(t *testing.T, env *testutil.Env) (link, invite int64) {
	t.Helper()
	testutil.Must(t, env.Pool.QueryRow(bg, `SELECT (SELECT clicks FROM short_links WHERE id = 'Link0001'),
		(SELECT clicks FROM referral_codes WHERE code = 'ABCD1234')`).Scan(&link, &invite))
	return link, invite
}

// withHook is a second client on the same Redis database whose commands go through h.
func withHook(env *testutil.Env, h redis.Hook) *redis.Client {
	opt, _ := redis.ParseURL(env.RedisURL)
	c := redis.NewClient(opt)
	c.AddHook(h)
	return c
}

func TestFlush(t *testing.T) {
	var none *Clicks
	none.Link(bg, "x") // a server without Redis counts nothing
	(&Clicks{}).Invite(bg, "x")

	env, c := setup(t)
	if err := c.Flush(bg); err != nil {
		t.Fatalf("nothing counted: %v", err)
	}
	c.Link(bg, "Link0001")
	c.Link(bg, "Link0001")
	c.Invite(bg, "ABCD1234")
	c.Link(bg, "Unknown01")
	// Fields a flush skips: not a count, not positive, unknown kind.
	env.Redis.HSet(bg, clicksKey, "s:Junk", "abc", "s:Zero", "0", "x:Other", "5")
	if err := c.Flush(bg); err != nil {
		t.Fatal(err)
	}
	if l, i := clicks(t, env); l != 2 || i != 1 {
		t.Fatalf("clicks %d %d", l, i)
	}
	if n, _ := env.Redis.Exists(bg, clicksKey).Result(); n != 0 {
		t.Fatal("counts left behind")
	}
	if keys, _ := env.Redis.Keys(bg, clicksKey+":flush:*").Result(); len(keys) != 0 {
		t.Fatalf("batch hash left: %v", keys)
	}
}

func TestFlushRedisFailures(t *testing.T) {
	env, c := setup(t)
	c.Link(bg, "Link0001")
	for _, h := range []testutil.RedisHook{testutil.FailRedis("rename", clicksKey), testutil.FailRedis("hgetall", clicksKey+":flush:")} {
		r := withHook(env, h)
		err := (&Clicks{Redis: r, Store: env.Store}).Flush(bg)
		r.Close()
		if !errors.Is(err, testutil.ErrRedisInjected) {
			t.Fatalf("flush: %v", err)
		}
	}
}

// A failed database write puts the counts back for the next flush; if that also
// fails, both errors are reported.
func TestFlushDatabaseFailure(t *testing.T) {
	env, c := setup(t)
	c.Link(bg, "Link0001")
	c.Invite(bg, "ABCD1234")
	restore := env.FailWrites("short_links", "UPDATE")
	if err := c.Flush(bg); err == nil {
		t.Fatal("failed write reported no error")
	}
	if l, i := clicks(t, env); l != 0 || i != 1 {
		t.Fatalf("clicks %d %d", l, i)
	}
	if v, _ := env.Redis.HGet(bg, clicksKey, "s:Link0001").Result(); v != "1" {
		t.Fatalf("link count not put back: %q", v)
	}
	r := withHook(env, testutil.FailRedis("hincrby", clicksKey))
	defer r.Close()
	err := (&Clicks{Redis: r, Store: env.Store}).Flush(bg)
	if !errors.Is(err, testutil.ErrRedisInjected) || err.Error() == testutil.ErrRedisInjected.Error() {
		t.Fatalf("want the write and the put-back errors: %v", err)
	}
	restore()
	if err := c.Flush(bg); err != nil {
		t.Fatal(err)
	}
	if l, _ := clicks(t, env); l != 0 {
		t.Fatalf("a count whose put-back failed is lost (best effort), got %d", l)
	}
}
