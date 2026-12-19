// Package feed ranks the Home tabs (For You, Following, Trending).
//
// For You (plan "Thuật toán feed trang chủ"): candidates from the catalog near the user's
// level, then a weighted score over topic match, level fit, content similarity, freshness,
// popularity and follows; finally a diversity pass (no more than 2 videos in a row from
// one channel) and ~10% exploration slots. Each served list gets a request id; the list
// is cached in Redis for paging (and, for a few minutes, for the next Home open), and a
// sample of the lists is logged to rec_requests for training later models.
package feed

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"math/rand/v2"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/redis/go-redis/v9"

	"github.com/solotubeapp/solo-tube/backend/internal/ids"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// ModelVersion identifies the ranking formula in logs (A/B tests compare versions).
const ModelVersion = "for_you_v1"

// Weights of the scoring formula; starting points to be tuned with A/B tests.
var Weights = struct {
	Topic, Level, Sim, Fresh, Pop, Follow float64
}{Topic: 0.30, Level: 0.25, Sim: 0.15, Fresh: 0.12, Pop: 0.10, Follow: 0.08}

// ErrBadCursor is returned for a cursor that cannot be decoded.
var ErrBadCursor = errors.New("bad cursor")

const (
	candidateLimit = 600
	listLimit      = 300
	listTTL        = 30 * time.Minute
	exploreEvery   = 10
	// Level bands: the normal window around the learner, and the wide one used while the
	// catalog is small (cold start) or the learner has watched most of the normal window.
	levelBand     = 1.5
	wideLevelBand = 4
	minCandidates = 60
)

// recLogItems is how many top items of a sampled list are logged (pages beyond it are
// rarely reached; the rank of each served card is in the events anyway).
const recLogItems = 100

// Service builds feeds.
type Service struct {
	Store *store.Store
	Redis *redis.Client
	// RecLogSample is the share (0..1) of ranked lists logged to rec_requests for
	// training later models; 0 logs none. A sample is enough to train on and keeps the
	// log from growing with every Home open.
	RecLogSample float64
	// CacheTTL is how long a learner's ranked For You list is reused for a fresh first
	// page (Home opens, tab switches, pull to refresh) before the candidate query runs
	// again; 0 ranks every time. Invalidate drops it when the learner's signals change.
	CacheTTL time.Duration
}

// sampled reports whether this list goes to rec_requests.
func (s *Service) sampled(rng *rand.Rand) bool {
	return s.RecLogSample > 0 && rng.Float64() < s.RecLogSample
}

// currentKey points at the request id of the learner's cached For You list.
func currentKey(user uuid.UUID) string { return "feed:cur:for_you:" + user.String() }

// Invalidate drops the learner's cached For You list, so the next Home open ranks
// again. Call it when something the ranking depends on changes: follows, mutes,
// feedback, a finished video, level or topics. Errors are ignored (the cache expires
// on its own within CacheTTL).
func (s *Service) Invalidate(ctx context.Context, user uuid.UUID) {
	if s == nil || s.Redis == nil {
		return
	}
	_ = s.Redis.Del(ctx, currentKey(user)).Err()
}

// cachedForYou serves the first page of the learner's cached list, if there is one.
func (s *Service) cachedForYou(ctx context.Context, user uuid.UUID, pageSize int) (Page, bool) {
	reqStr, err := s.Redis.Get(ctx, currentKey(user)).Result()
	if err != nil {
		return Page{}, false
	}
	req, err := uuid.Parse(reqStr)
	if err != nil {
		return Page{}, false
	}
	p, err := s.fromCache(ctx, user, "for_you", req.String()+":0", pageSize)
	if err != nil || len(p.Items) == 0 {
		return Page{}, false
	}
	return p, true
}

// Page is one page of a feed.
type Page struct {
	Items      []store.VideoCard `json:"items"`
	NextCursor string            `json:"next_cursor,omitempty"`
	RequestID  string            `json:"request_id,omitempty"`
}

type scored struct {
	store.Candidate
	Score   float64            `json:"score"`
	Explore bool               `json:"explore,omitempty"`
	Parts   map[string]float64 `json:"parts"`
}

// Score computes the ranking score of one candidate for a user at level.
func Score(c store.Candidate, level float32, now time.Time) (float64, map[string]float64) {
	target := float64(level) + 0.3 // slightly above the learner's level ("i+1")
	levelFit := math.Max(0, 1-math.Abs(float64(c.Level)-target)/1.5)
	ageDays := math.Max(0, now.Sub(c.PublishedAt).Hours()/24)
	fresh := math.Exp(-ageDays / 30)
	follow := 0.0
	if c.Followed {
		follow = 1
	}
	parts := map[string]float64{
		"topic": math.Min(1, float64(c.TopicScore)), "level": levelFit, "sim": math.Max(0, float64(c.Similarity)),
		"fresh": fresh, "pop": float64(c.Popularity), "follow": follow,
	}
	s := Weights.Topic*parts["topic"] + Weights.Level*parts["level"] + Weights.Sim*parts["sim"] +
		Weights.Fresh*parts["fresh"] + Weights.Pop*parts["pop"] + Weights.Follow*parts["follow"]
	return s, parts
}

// Rank orders candidates: score, exploration slots, then channel diversity.
func Rank(cands []store.Candidate, level float32, now time.Time, rng *rand.Rand) []scored {
	main, explore := make([]scored, 0, len(cands)), []scored{}
	for _, c := range cands {
		s, parts := Score(c, level, now)
		s += rng.Float64() * 0.02 // tiny jitter so equal scores don't always show in the same order
		sc := scored{Candidate: c, Score: s, Parts: parts}
		if c.TopicScore == 0 && !c.Followed {
			sc.Explore = true
			explore = append(explore, sc)
		} else {
			main = append(main, sc)
		}
	}
	sort.SliceStable(main, func(i, j int) bool { return main[i].Score > main[j].Score })
	sort.SliceStable(explore, func(i, j int) bool { return explore[i].Score > explore[j].Score })
	// Interleave: every exploreEvery-th slot goes to the best off-topic video.
	merged := make([]scored, 0, len(cands))
	for len(main) > 0 || len(explore) > 0 {
		if len(explore) > 0 && (len(main) == 0 || (len(merged)+1)%exploreEvery == 0) {
			merged = append(merged, explore[0])
			explore = explore[1:]
			continue
		}
		merged = append(merged, main[0])
		main = main[1:]
	}
	return diversify(merged, 2)
}

// diversify reorders so no channel appears more than maxRun times in a row, pulling the
// next best video from another channel forward when needed.
func diversify(in []scored, maxRun int) []scored {
	out := make([]scored, 0, len(in))
	pending := append([]scored(nil), in...)
	for len(pending) > 0 {
		pick := 0
		if n := len(out); n >= maxRun {
			last := out[n-1].ChannelID
			run := true
			for k := 1; k <= maxRun; k++ {
				if out[n-k].ChannelID != last {
					run = false
					break
				}
			}
			if run {
				for i, p := range pending {
					if p.ChannelID != last {
						pick = i
						break
					}
				}
			}
		}
		out = append(out, pending[pick])
		pending = append(pending[:pick], pending[pick+1:]...)
	}
	return out
}

// ForYou serves one page of the For You tab.
func (s *Service) ForYou(ctx context.Context, user uuid.UUID, level float32, cursor string, pageSize int) (Page, error) {
	if cursor != "" {
		return s.fromCache(ctx, user, "for_you", cursor, pageSize)
	}
	if s.CacheTTL > 0 {
		if p, ok := s.cachedForYou(ctx, user, pageSize); ok {
			return p, nil
		}
	}
	cands, err := s.Store.ForYouCandidates(ctx, user, level, levelBand, candidateLimit)
	if err != nil {
		return Page{}, err
	}
	if len(cands) < minCandidates {
		// The scorer already ranks off-level videos lower, so widening only adds a tail.
		if cands, err = s.Store.ForYouCandidates(ctx, user, level, wideLevelBand, candidateLimit); err != nil {
			return Page{}, err
		}
	}
	reqID := ids.New()
	rng := rand.New(rand.NewPCG(uint64(time.Now().UnixNano()), uint64(reqID.ID())))
	ranked := Rank(cands, level, time.Now(), rng)
	if len(ranked) > listLimit {
		ranked = ranked[:listLimit]
	}
	idsList := make([]string, len(ranked))
	for i, r := range ranked {
		idsList[i] = r.VideoID
	}
	if s.sampled(rng) {
		logItems := make([]map[string]any, 0, min(len(ranked), recLogItems))
		for i, r := range ranked[:min(len(ranked), recLogItems)] {
			logItems = append(logItems, map[string]any{"v": r.VideoID, "rank": i, "score": round3(r.Score), "explore": r.Explore, "parts": roundMap(r.Parts)})
		}
		if b, err := json.Marshal(logItems); err == nil {
			_ = s.Store.SaveRecRequest(ctx, reqID, user, "for_you", ModelVersion, b)
		}
	}
	p, err := s.storeAndPage(ctx, user, "for_you", reqID, idsList, pageSize)
	if err == nil && s.CacheTTL > 0 && len(p.Items) > 0 {
		_ = s.Redis.Set(ctx, currentKey(user), reqID.String(), s.CacheTTL).Err()
	}
	return p, err
}

// Trending serves one page of the Trending tab.
func (s *Service) Trending(ctx context.Context, user uuid.UUID, level float32, cursor string, pageSize int) (Page, error) {
	if cursor != "" {
		return s.fromCache(ctx, user, "trending", cursor, pageSize)
	}
	idsList, err := s.Store.TrendingIDs(ctx, user, level, levelBand, 200)
	if err != nil {
		return Page{}, err
	}
	if len(idsList) < minCandidates {
		if idsList, err = s.Store.TrendingIDs(ctx, user, level, wideLevelBand, 200); err != nil {
			return Page{}, err
		}
	}
	return s.storeAndPage(ctx, user, "trending", ids.New(), idsList, pageSize)
}

// Following serves one page of the Following tab (keyset pagination, no cache needed).
func (s *Service) Following(ctx context.Context, user uuid.UUID, cursor string, pageSize int) (Page, error) {
	var ts time.Time
	var lastID string
	if cursor != "" {
		parts := strings.SplitN(cursor, "_", 2)
		ns, err := strconv.ParseInt(parts[0], 10, 64)
		if err != nil || len(parts) != 2 {
			return Page{}, ErrBadCursor
		}
		ts, lastID = time.Unix(0, ns), parts[1]
	}
	cards, err := s.Store.FollowingFeed(ctx, user, ts, lastID, pageSize+1)
	if err != nil {
		return Page{}, err
	}
	p := Page{Items: cards}
	if len(cards) > pageSize {
		p.Items = cards[:pageSize]
		last := p.Items[pageSize-1]
		p.NextCursor = fmt.Sprintf("%d_%s", last.PublishedAt.UnixNano(), last.ID)
	}
	return p, nil
}

func listKey(user uuid.UUID, surface string, req uuid.UUID) string {
	return "feed:" + surface + ":" + user.String() + ":" + req.String()
}

func (s *Service) storeAndPage(ctx context.Context, user uuid.UUID, surface string, req uuid.UUID, list []string, pageSize int) (Page, error) {
	// Lists longer than a page are kept for paging; with the For You cache on, every
	// list is (a cached first page is read back from it).
	if len(list) > pageSize || (s.CacheTTL > 0 && surface == "for_you") {
		b, _ := json.Marshal(list)
		if err := s.Redis.Set(ctx, listKey(user, surface, req), b, listTTL).Err(); err != nil {
			list = list[:pageSize] // Redis down: serve the first page without paging rather than fail
		}
	}
	return s.page(ctx, user, req, list, 0, pageSize)
}

func (s *Service) fromCache(ctx context.Context, user uuid.UUID, surface, cursor string, pageSize int) (Page, error) {
	reqStr, offStr, ok := strings.Cut(cursor, ":")
	req, err := uuid.Parse(reqStr)
	off, err2 := strconv.Atoi(offStr)
	if !ok || err != nil || err2 != nil || off < 0 {
		return Page{}, ErrBadCursor
	}
	b, err := s.Redis.Get(ctx, listKey(user, surface, req)).Bytes()
	if err == redis.Nil {
		return Page{Items: []store.VideoCard{}}, nil // expired list: the app refreshes from the top
	}
	if err != nil {
		return Page{}, err
	}
	var list []string
	if err := json.Unmarshal(b, &list); err != nil {
		return Page{}, err
	}
	return s.page(ctx, user, req, list, off, pageSize)
}

func (s *Service) page(ctx context.Context, user uuid.UUID, req uuid.UUID, list []string, off, pageSize int) (Page, error) {
	if off >= len(list) {
		return Page{Items: []store.VideoCard{}, RequestID: req.String()}, nil
	}
	end := min(off+pageSize, len(list))
	cards, err := s.Store.CardsByIDs(ctx, user, list[off:end])
	if err != nil {
		return Page{}, err
	}
	p := Page{Items: cards, RequestID: req.String()}
	if end < len(list) {
		p.NextCursor = fmt.Sprintf("%s:%d", req, end)
	}
	return p, nil
}

func round3(x float64) float64 { return math.Round(x*1000) / 1000 }

func roundMap(m map[string]float64) map[string]float64 {
	out := make(map[string]float64, len(m))
	for k, v := range m {
		out[k] = round3(v)
	}
	return out
}
