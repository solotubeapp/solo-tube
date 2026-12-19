package httpapi

import (
	"context"
	"errors"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/redis/go-redis/v9"
)

// redisHook runs fn before each Redis command; an error from fn fails the command
// without sending it.
type redisHook struct {
	fn func(cmd redis.Cmder) error
}

func (h redisHook) DialHook(next redis.DialHook) redis.DialHook { return next }
func (h redisHook) ProcessPipelineHook(next redis.ProcessPipelineHook) redis.ProcessPipelineHook {
	return next
}

func (h redisHook) ProcessHook(next redis.ProcessHook) redis.ProcessHook {
	return func(ctx context.Context, cmd redis.Cmder) error {
		if err := h.fn(cmd); err != nil {
			cmd.SetErr(err)
			return err
		}
		return next(ctx, cmd)
	}
}

// failRedis fails the commands named name (lower case; "evalsha" for the scripts)
// whose first key starts with prefix.
func failRedis(name, prefix string) redisHook {
	return redisHook{fn: func(cmd redis.Cmder) error {
		a, keyAt := cmd.Args(), 1
		if name == "evalsha" || name == "eval" {
			keyAt = 3
		}
		if strings.ToLower(cmd.Name()) == name && len(a) > keyAt {
			if k, ok := a[keyAt].(string); ok && strings.HasPrefix(k, prefix) {
				return errors.New("injected redis failure")
			}
		}
		return nil
	}}
}

// scriptHook lets a test act on the Lua scripts the translation quota runs: before is
// called with the script's 1-based run number and its key and word arguments.
func scriptHook(before func(n int, key, word string) error) redisHook {
	var n atomic.Int32
	return redisHook{fn: func(cmd redis.Cmder) error {
		if name := strings.ToLower(cmd.Name()); name == "evalsha" || name == "eval" {
			if a := cmd.Args(); len(a) >= 5 {
				if key, ok := a[3].(string); ok && strings.HasPrefix(key, "tr:") {
					return before(int(n.Add(1)), key, a[4].(string))
				}
			}
		}
		return nil
	}}
}

// When Redis cannot count, translations are allowed rather than refused.
func TestTranslationQuotaRedisDown(t *testing.T) {
	e := setup(t)
	const tok = "dev:trredis"
	words := e.fillDictionary(21)
	down := errors.New("redis down")
	var runs, failAt atomic.Int32
	failAt.Store(1)
	e.rdb.AddHook(scriptHook(func(n int, _, _ string) error {
		runs.Store(int32(n))
		if int32(n) == failAt.Load() {
			return down
		}
		return nil
	}))
	if code, hd, out := e.lookup(tok, words[0], "tap"); code != 200 || out.Meaning == "" || hd.Get("X-Translations-Used") != "0" {
		t.Fatalf("first script down: %d %v", code, hd)
	}
	failAt.Store(0)
	for i := range TranslationsFreePerDay {
		if code, _, _ := e.lookup(tok, words[i], "tap"); code != 200 {
			t.Fatalf("tap %d: %d", i, code)
		}
	}
	// Past the daily words the second script (the bonus check) fails: allowed too.
	failAt.Store(runs.Load() + 2)
	if code, _, out := e.lookup(tok, words[TranslationsFreePerDay], "tap"); code != 200 || out.Meaning == "" {
		t.Fatalf("second script down: %d %+v", code, out)
	}
}

// A concurrent tap of the same word pays for it between the two scripts: this one is free.
func TestTranslationPaidConcurrently(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	const tok = "dev:trconc"
	words := e.fillDictionary(21)
	for i := range TranslationsFreePerDay {
		e.lookup(tok, words[i], "tap")
	}
	uid := e.userID(tok)
	must(t, e.st.AddBonusTranslations(ctx, uid, 3))
	start := int32(-1)
	e.rdb.AddHook(scriptHook(func(n int, key, word string) error {
		if start < 0 {
			start = int32(n)
		}
		if n == int(start)+1 { // the second script of this tap
			return e.rdb.SAdd(ctx, key, word).Err()
		}
		return nil
	}))
	code, hd, _ := e.lookup(tok, words[TranslationsFreePerDay], "tap")
	if code != 200 || hd.Get("X-Translations-Bonus") != "3" {
		t.Fatalf("paid concurrently: %d %v", code, hd)
	}
	if n, _ := e.st.BonusTranslations(ctx, uid); n != 3 {
		t.Fatalf("bonus spent twice: %d left", n)
	}
}

func TestTranslationStoreFailures(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	const tok = "dev:trfail"
	words := e.fillDictionary(21)
	uid := e.userID(tok)
	for i := range TranslationsFreePerDay {
		e.lookup(tok, words[i], "tap")
	}
	must(t, e.st.AddBonusTranslations(ctx, uid, 2))

	// The refund of a bonus for a failed lookup cannot be written: logged, the answer stands.
	restore := e.failQuery("users", "%bonus_translations = bonus_translations + %")
	if code, _, _ := e.lookup(tok, "qwertyzz", "tap"); code != 404 {
		t.Fatalf("unknown word: %d", code)
	}
	restore()
	if n, _ := e.st.BonusTranslations(ctx, uid); n != 1 {
		t.Fatalf("bonus after failed refund: %d", n)
	}

	restore = e.failQuery("user_devices", "%SELECT u.premium_until, d.premium_at%")
	if code, _, _ := e.lookup(tok, words[0], "tap"); code != 500 {
		t.Fatalf("access down: %d", code)
	}
	restore()
	if code, _, b := e.raw("GET", "/v1/translations/quota?tz_offset=abc", tok, "", nil); code != 400 || errCode(b) != "bad_tz" {
		t.Fatalf("bad offset: %d %s", code, b)
	}
	defer e.failQuery("users", "%SELECT bonus_translations FROM users%")()
	if code, _, b := e.raw("GET", "/v1/translations/quota", tok, "", nil); code != 500 || errCode(b) != "internal" {
		t.Fatalf("quota bonus: %d %s", code, b)
	}
}
