package feed

import (
	"context"
	"encoding/json"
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

// ClipModelVersion identifies the clip ranking formula in rec_requests.
const ClipModelVersion = "clips_v1"

// ClipWeights blend the video score (topic, level, freshness, popularity, follows: the
// same formula as Home) with the clip's own quality; clips seen in the last days sink
// to the end of the list instead of disappearing (small catalogs stay watchable).
var ClipWeights = struct {
	Video, Quality, SeenPenalty float64
}{Video: 0.8, Quality: 0.2, SeenPenalty: 1}

const clipCandidateLimit = 400

// ClipPage is one page of a clip feed.
type ClipPage struct {
	Items      []store.ClipCard `json:"items"`
	NextCursor string           `json:"next_cursor,omitempty"`
	RequestID  string           `json:"request_id,omitempty"`
}

type scoredClip struct {
	store.ClipCandidate
	Score float64
	Parts map[string]float64
}

// ClipScore computes the ranking score of one clip for a learner at level.
func ClipScore(c store.ClipCandidate, level float32, now time.Time) (float64, map[string]float64) {
	vs, parts := Score(store.Candidate{
		VideoID: c.VideoID, ChannelID: c.ChannelID, Level: c.Level, Popularity: c.Popularity,
		PublishedAt: c.PublishedAt, TopicScore: c.TopicScore, Followed: c.Followed,
	}, level, now)
	// Clips have no content vector of their own: redistribute the similarity weight
	// so a perfect clip still scores 1.
	vs /= 1 - Weights.Sim
	delete(parts, "sim")
	parts["quality"] = float64(c.Quality)
	s := ClipWeights.Video*vs + ClipWeights.Quality*float64(c.Quality)
	if c.Seen {
		parts["seen"] = 1
		s -= ClipWeights.SeenPenalty
	}
	return s, parts
}

// RankClips orders clip candidates by score, then spreads them out: never two clips of
// the same video in a row and at most two of one channel in a row; clips seen in the
// last days come after all the others.
func RankClips(cands []store.ClipCandidate, level float32, now time.Time, rng *rand.Rand) []scoredClip {
	out := make([]scoredClip, len(cands))
	for i, c := range cands {
		s, parts := ClipScore(c, level, now)
		out[i] = scoredClip{ClipCandidate: c, Score: s + rng.Float64()*0.02, Parts: parts}
	}
	sort.SliceStable(out, func(i, j int) bool { return out[i].Score > out[j].Score })
	// Recently seen clips form a tail of their own, so spreading never pulls one ahead
	// of a clip the learner hasn't seen.
	fresh, seen := make([]scoredClip, 0, len(out)), []scoredClip{}
	for _, c := range out {
		if c.Seen {
			seen = append(seen, c)
		} else {
			fresh = append(fresh, c)
		}
	}
	return append(spreadClips(fresh), spreadClips(seen)...)
}

// spreadClips greedily takes the best remaining clip that neither repeats the last
// clip's video nor makes a run of three from one channel. When no clip meets both
// rules (few channels), the video rule alone applies; when even that fails (a
// one-video catalog), the best clip is taken anyway.
func spreadClips(in []scoredClip) []scoredClip {
	out := make([]scoredClip, 0, len(in))
	pending := append([]scoredClip(nil), in...)
	for len(pending) > 0 {
		pick := 0
		if n := len(out); n > 0 {
			newVideo := func(p scoredClip) bool { return p.VideoID != out[n-1].VideoID }
			channelOK := func(p scoredClip) bool {
				return n < 2 || p.ChannelID != out[n-1].ChannelID || p.ChannelID != out[n-2].ChannelID
			}
			pick = indexOf(pending, func(p scoredClip) bool { return newVideo(p) && channelOK(p) })
			if pick < 0 {
				pick = max(0, indexOf(pending, newVideo))
			}
		}
		out = append(out, pending[pick])
		pending = append(pending[:pick], pending[pick+1:]...)
	}
	return out
}

func indexOf(list []scoredClip, ok func(scoredClip) bool) int {
	for i, p := range list {
		if ok(p) {
			return i
		}
	}
	return -1
}

// ClipsForYou serves one page of the Clips "For You" tab. The ranked list is cached
// in Redis for paging, like the Home feed.
func (s *Service) ClipsForYou(ctx context.Context, user uuid.UUID, level float32, cursor string, pageSize int) (ClipPage, error) {
	const surface = "clips_for_you"
	if cursor != "" {
		req, off, err := parseListCursor(cursor)
		if err != nil {
			return ClipPage{}, err
		}
		b, err := s.Redis.Get(ctx, listKey(user, surface, req)).Bytes()
		if err == redis.Nil {
			return ClipPage{Items: []store.ClipCard{}}, nil // expired list: the app refreshes from the top
		}
		if err != nil {
			return ClipPage{}, err
		}
		var list []uuid.UUID
		if err := json.Unmarshal(b, &list); err != nil {
			return ClipPage{}, err
		}
		return s.clipPage(ctx, user, req, list, off, pageSize)
	}
	cands, err := s.Store.ClipCandidates(ctx, user, level, levelBand, clipCandidateLimit)
	if err != nil {
		return ClipPage{}, err
	}
	if len(cands) < minCandidates {
		if cands, err = s.Store.ClipCandidates(ctx, user, level, wideLevelBand, clipCandidateLimit); err != nil {
			return ClipPage{}, err
		}
	}
	reqID := ids.New()
	rng := rand.New(rand.NewPCG(uint64(time.Now().UnixNano()), uint64(reqID.ID())))
	ranked := RankClips(cands, level, time.Now(), rng)
	if len(ranked) > listLimit {
		ranked = ranked[:listLimit]
	}
	list := make([]uuid.UUID, len(ranked))
	for i, r := range ranked {
		list[i] = r.ClipID
	}
	if s.sampled(rng) {
		logItems := make([]map[string]any, 0, min(len(ranked), recLogItems))
		for i, r := range ranked[:min(len(ranked), recLogItems)] {
			logItems = append(logItems, map[string]any{"c": r.ClipID, "v": r.VideoID, "rank": i, "score": round3(r.Score), "parts": roundMap(r.Parts)})
		}
		if b, err := json.Marshal(logItems); err == nil {
			_ = s.Store.SaveRecRequest(ctx, reqID, user, surface, ClipModelVersion, b)
		}
	}
	if len(list) > pageSize {
		b, _ := json.Marshal(list)
		if err := s.Redis.Set(ctx, listKey(user, surface, reqID), b, listTTL).Err(); err != nil {
			list = list[:pageSize] // Redis down: serve the first page without paging rather than fail
		}
	}
	return s.clipPage(ctx, user, reqID, list, 0, pageSize)
}

func parseListCursor(cursor string) (uuid.UUID, int, error) {
	reqStr, offStr, ok := strings.Cut(cursor, ":")
	req, err := uuid.Parse(reqStr)
	off, err2 := strconv.Atoi(offStr)
	if !ok || err != nil || err2 != nil || off < 0 {
		return uuid.Nil, 0, ErrBadCursor
	}
	return req, off, nil
}

func (s *Service) clipPage(ctx context.Context, user, req uuid.UUID, list []uuid.UUID, off, pageSize int) (ClipPage, error) {
	if off >= len(list) {
		return ClipPage{Items: []store.ClipCard{}, RequestID: req.String()}, nil
	}
	end := min(off+pageSize, len(list))
	cards, err := s.Store.ClipCardsByIDs(ctx, user, list[off:end])
	if err != nil {
		return ClipPage{}, err
	}
	p := ClipPage{Items: cards, RequestID: req.String()}
	if end < len(list) {
		p.NextCursor = fmt.Sprintf("%s:%d", req, end)
	}
	return p, nil
}

// ClipsFollowing serves one page of the Clips "Following" tab (keyset pagination:
// newest video first, each video's clips in order).
func (s *Service) ClipsFollowing(ctx context.Context, user uuid.UUID, cursor string, pageSize int) (ClipPage, error) {
	key, err := parseClipKey(cursor)
	if err != nil {
		return ClipPage{}, err
	}
	cards, err := s.Store.FollowingClips(ctx, user, key, pageSize+1)
	if err != nil {
		return ClipPage{}, err
	}
	p := ClipPage{Items: cards}
	if len(cards) > pageSize {
		p.Items = cards[:pageSize]
		l := p.Items[pageSize-1]
		p.NextCursor = ClipKeyCursor(store.ClipKey{PublishedAt: l.Video.PublishedAt, VideoID: l.VideoID, StartSec: l.StartSec})
	}
	return p, nil
}

// ClipKeyCursor encodes a Following position as "<published µs>_<start>_<video id>"
// (the video id goes last: it may itself contain "_").
func ClipKeyCursor(k store.ClipKey) string {
	return strconv.FormatInt(k.PublishedAt.UnixMicro(), 10) + "_" +
		strconv.FormatFloat(float64(k.StartSec), 'g', -1, 32) + "_" + k.VideoID
}

func parseClipKey(cursor string) (store.ClipKey, error) {
	if cursor == "" {
		return store.ClipKey{}, nil
	}
	parts := strings.SplitN(cursor, "_", 3)
	if len(parts) != 3 {
		return store.ClipKey{}, ErrBadCursor
	}
	us, err := strconv.ParseInt(parts[0], 10, 64)
	start, err2 := strconv.ParseFloat(parts[1], 32)
	if err != nil || err2 != nil || us <= 0 || us > math.MaxInt64/2 || start < 0 || len(parts[2]) == 0 || len(parts[2]) > 20 {
		return store.ClipKey{}, ErrBadCursor
	}
	return store.ClipKey{PublishedAt: time.UnixMicro(us), VideoID: parts[2], StartSec: float32(start)}, nil
}

// SavedClips serves one page of the learner's saved clips (keyset pagination).
func (s *Service) SavedClips(ctx context.Context, user uuid.UUID, cursor string, pageSize int) (ClipPage, error) {
	ts, last, err := parseKeyset(cursor)
	if err != nil {
		return ClipPage{}, err
	}
	cards, err := s.Store.SavedClips(ctx, user, ts, last, pageSize+1)
	if err != nil {
		return ClipPage{}, err
	}
	p := ClipPage{Items: cards}
	if len(cards) > pageSize {
		p.Items = cards[:pageSize]
		l := p.Items[pageSize-1]
		p.NextCursor = KeysetCursor(*l.SavedAt, l.ID)
	}
	return p, nil
}

// KeysetCursor encodes a (time, clip id) position.
func KeysetCursor(ts time.Time, id uuid.UUID) string {
	return strconv.FormatInt(ts.UnixMicro(), 10) + "_" + id.String()
}

func parseKeyset(cursor string) (time.Time, uuid.UUID, error) {
	if cursor == "" {
		return time.Time{}, uuid.Nil, nil
	}
	tsStr, idStr, ok := strings.Cut(cursor, "_")
	us, err := strconv.ParseInt(tsStr, 10, 64)
	id, err2 := uuid.Parse(idStr)
	if !ok || err != nil || err2 != nil || us <= 0 || us > math.MaxInt64/2 {
		return time.Time{}, uuid.Nil, ErrBadCursor
	}
	return time.UnixMicro(us), id, nil
}
