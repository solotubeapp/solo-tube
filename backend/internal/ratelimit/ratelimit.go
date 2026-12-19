// Package ratelimit holds the atomic Redis primitives behind the API's limits.
//
// Every counter is created and given its expiry in one server-side script, so a crash
// or a lost connection between the two steps can never leave a key that lives forever
// (which would lock its owner out for good).
package ratelimit

import (
	"context"
	"time"

	"github.com/redis/go-redis/v9"
)

// incrScript increments KEYS[1] and makes sure it expires: on creation, and also when
// an older key somehow has no expiry (PTTL -1), so such keys heal themselves.
var incrScript = redis.NewScript(`
local n = redis.call('INCR', KEYS[1])
if n == 1 or redis.call('PTTL', KEYS[1]) < 0 then
	redis.call('PEXPIRE', KEYS[1], ARGV[1])
end
return n`)

// Incr adds one to the counter key and returns the new count. The key expires ttl
// after it was created.
func Incr(ctx context.Context, rdb redis.Scripter, key string, ttl time.Duration) (int64, error) {
	return incrScript.Run(ctx, rdb, []string{key}, ttl.Milliseconds()).Int64()
}

// distinctScript adds ARGV[1] to the set KEYS[1] unless the set already holds ARGV[2]
// members; an element already in the set is always accepted. Returns 1 when accepted,
// 0 when the cap was reached. The set expires ARGV[3] ms after it was created.
var distinctScript = redis.NewScript(`
if redis.call('SISMEMBER', KEYS[1], ARGV[1]) == 1 then
	return 1
end
if redis.call('SCARD', KEYS[1]) >= tonumber(ARGV[2]) then
	return 0
end
redis.call('SADD', KEYS[1], ARGV[1])
if redis.call('PTTL', KEYS[1]) < 0 then
	redis.call('PEXPIRE', KEYS[1], ARGV[3])
end
return 1`)

// Distinct records member in the set key and reports whether it is within the cap of
// limit distinct members per ttl window (members seen before are always allowed).
// It bounds how many different things (videos, addresses) one caller can touch.
func Distinct(ctx context.Context, rdb redis.Scripter, key, member string, limit int64, ttl time.Duration) (bool, error) {
	n, err := distinctScript.Run(ctx, rdb, []string{key}, member, limit, ttl.Milliseconds()).Int64()
	return n == 1, err
}
