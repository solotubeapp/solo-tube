package httpapi

import (
	"fmt"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"
)

// A full cache evicts its least recently used entries one by one; it is never wiped,
// so the users seen most recently keep their entries (final review #11).
func TestUserCacheEvictsLRUNotEverything(t *testing.T) {
	c := &userCache{capacity: cacheShards * 4} // 4 entries per shard
	hot := uuid.New()
	c.put("hot", hot)
	for i := range cacheShards * 40 {
		c.put(fmt.Sprintf("k%d", i), uuid.New())
		if i%8 == 0 {
			if _, ok := c.get("hot"); !ok { // keeps "hot" recently used
				t.Fatalf("hot entry evicted after %d puts", i)
			}
		}
	}
	if n := c.len(); n > cacheShards*4 || n < cacheShards*3 {
		t.Fatalf("len = %d, want about the capacity %d", n, cacheShards*4)
	}
	if id, ok := c.get("hot"); !ok || id != hot {
		t.Fatal("recently used entry lost")
	}
	if _, ok := c.get("k0"); ok {
		t.Fatal("oldest entry still cached")
	}
	last := fmt.Sprintf("k%d", cacheShards*40-1)
	if !c.seen(last) {
		t.Fatal("newest entry missing")
	}
}

func TestUserCacheTTLAndDrop(t *testing.T) {
	now := time.Now()
	c := &userCache{ttl: time.Minute, now: func() time.Time { return now }}
	a, b := uuid.New(), uuid.New()
	c.put("a1", a)
	c.put("a2", a)
	c.put("b", b)
	if !c.seen("a1") || !c.seen("b") {
		t.Fatal("fresh entries missing")
	}
	c.drop(a)
	if c.seen("a1") || c.seen("a2") || !c.seen("b") {
		t.Fatal("drop removed the wrong entries")
	}
	now = now.Add(61 * time.Second)
	if c.seen("b") {
		t.Fatal("expired entry served")
	}
	if c.len() != 0 {
		t.Fatalf("expired entry kept: %d", c.len())
	}
	// Expiry carries jitter of at most a tenth of the TTL.
	c.put("c", b)
	now = now.Add(53 * time.Second)
	if !c.seen("c") {
		t.Fatal("entry expired before 90% of its TTL")
	}
}

func TestUserCacheConcurrent(t *testing.T) {
	c := &userCache{capacity: 1024}
	var wg sync.WaitGroup
	for g := range 8 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			id := uuid.New()
			for i := range 2000 {
				k := fmt.Sprintf("g%d-%d", g, i%300)
				c.put(k, id)
				c.get(k)
				if i%500 == 0 {
					c.drop(id)
				}
			}
		}()
	}
	wg.Wait()
	if c.len() > 1024 {
		t.Fatalf("over capacity: %d", c.len())
	}
}
