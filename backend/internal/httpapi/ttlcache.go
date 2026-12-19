package httpapi

import (
	"container/list"
	"hash/maphash"
	"math/rand/v2"
	"sync"
	"time"

	"github.com/google/uuid"
)

// userCache maps keys (verified identities, user|device|key triples) to user ids for a
// few minutes so most requests need no database round trip.
//
// It is a sharded LRU with a per-entry TTL: when a shard is full only its least
// recently used entry goes, so a burst of new users never empties the cache (a full
// wipe would send every active user back to the database at the same moment). Expiry
// times carry a little jitter so entries filled together (after a deploy) do not all
// expire together either. The zero value is ready to use.
type userCache struct {
	once   sync.Once
	seed   maphash.Seed
	shards [cacheShards]cacheShard
	// Capacity (all shards together) and TTL; zero means the defaults below.
	capacity int
	ttl      time.Duration
	now      func() time.Time // tests
}

const (
	cacheShards          = 64
	defaultCacheCapacity = 256 * 1024
	defaultCacheTTL      = 5 * time.Minute
)

type cacheShard struct {
	mu  sync.Mutex
	m   map[string]*list.Element
	lru list.List // front: most recently used
	cap int
}

type cacheEntry struct {
	key string
	id  uuid.UUID
	exp time.Time
}

func (c *userCache) init() {
	c.once.Do(func() {
		c.seed = maphash.MakeSeed()
		if c.capacity <= 0 {
			c.capacity = defaultCacheCapacity
		}
		if c.ttl <= 0 {
			c.ttl = defaultCacheTTL
		}
		if c.now == nil {
			c.now = time.Now
		}
		per := max(1, c.capacity/cacheShards)
		for i := range c.shards {
			c.shards[i].m = make(map[string]*list.Element)
			c.shards[i].cap = per
		}
	})
}

func (c *userCache) shard(k string) *cacheShard {
	c.init()
	return &c.shards[maphash.String(c.seed, k)%cacheShards]
}

func (c *userCache) get(k string) (uuid.UUID, bool) {
	sh := c.shard(k)
	sh.mu.Lock()
	defer sh.mu.Unlock()
	el, ok := sh.m[k]
	if !ok {
		return uuid.Nil, false
	}
	e := el.Value.(*cacheEntry)
	if c.now().After(e.exp) {
		sh.lru.Remove(el)
		delete(sh.m, k)
		return uuid.Nil, false
	}
	sh.lru.MoveToFront(el)
	return e.id, true
}

func (c *userCache) put(k string, id uuid.UUID) {
	sh := c.shard(k)
	// Up to 10% shorter, so entries written together expire spread out.
	exp := c.now().Add(c.ttl - time.Duration(rand.Int64N(int64(c.ttl)/10+1)))
	sh.mu.Lock()
	defer sh.mu.Unlock()
	if el, ok := sh.m[k]; ok {
		e := el.Value.(*cacheEntry)
		e.id, e.exp = id, exp
		sh.lru.MoveToFront(el)
		return
	}
	for sh.lru.Len() >= sh.cap {
		old := sh.lru.Back()
		sh.lru.Remove(old)
		delete(sh.m, old.Value.(*cacheEntry).key)
	}
	sh.m[k] = sh.lru.PushFront(&cacheEntry{key: k, id: id, exp: exp})
}

// seen reports whether k was put within the last few minutes.
func (c *userCache) seen(k string) bool {
	_, ok := c.get(k)
	return ok
}

// drop forgets every entry of a user (account deleted or merged away). Rare, so a scan
// of the shards is fine.
func (c *userCache) drop(id uuid.UUID) {
	c.init()
	for i := range c.shards {
		sh := &c.shards[i]
		sh.mu.Lock()
		for el := sh.lru.Front(); el != nil; {
			next := el.Next()
			if e := el.Value.(*cacheEntry); e.id == id {
				sh.lru.Remove(el)
				delete(sh.m, e.key)
			}
			el = next
		}
		sh.mu.Unlock()
	}
}

// len is the number of entries held (tests).
func (c *userCache) len() int {
	c.init()
	n := 0
	for i := range c.shards {
		c.shards[i].mu.Lock()
		n += c.shards[i].lru.Len()
		c.shards[i].mu.Unlock()
	}
	return n
}
