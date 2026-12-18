package httpapi

import (
	"errors"
	"math"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/feed"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/vocab"
)

// ---------------------------------------------------------------- Profile & Channel pages (wave 2, QA #10)

// listedCursor encodes a (time, video id) position: "<µs>_<video id>" (the id goes last:
// YouTube ids may contain "_").
func listedCursor(ts time.Time, id string) string {
	return strconv.FormatInt(ts.UnixMicro(), 10) + "_" + id
}

func parseListedCursor(cursor string) (time.Time, string, bool) {
	if cursor == "" {
		return time.Time{}, "", true
	}
	tsStr, id, ok := strings.Cut(cursor, "_")
	us, err := strconv.ParseInt(tsStr, 10, 64)
	if !ok || err != nil || us <= 0 || us > math.MaxInt64/2 || !reVideoID.MatchString(id) {
		return time.Time{}, "", false
	}
	return time.UnixMicro(us), id, true
}

type listedPage struct {
	Items      []store.ListedVideo `json:"items"`
	NextCursor string              `json:"next_cursor,omitempty"`
	Total      *int                `json:"total,omitempty"` // first page of saved videos only
}

func (s *Server) writeListed(w http.ResponseWriter, r *http.Request,
	load func(before time.Time, beforeID string, limit int) ([]store.ListedVideo, error)) (listedPage, bool) {
	ts, id, ok := parseListedCursor(clip(r.URL.Query().Get("cursor"), 200))
	if !ok {
		writeErr(w, http.StatusBadRequest, "bad_cursor", "invalid cursor")
		return listedPage{}, false
	}
	items, err := load(ts, id, pageSize+1)
	if err != nil {
		s.internal(w, r, err)
		return listedPage{}, false
	}
	p := listedPage{Items: items}
	if len(items) > pageSize {
		p.Items = items[:pageSize]
		l := p.Items[pageSize-1]
		p.NextCursor = listedCursor(l.At, l.ID)
	}
	return p, true
}

// getSavedVideos serves GET /v1/me/saved-videos?cursor= (most recently saved first; the
// first page also carries the total for the Profile row).
func (s *Server) getSavedVideos(w http.ResponseWriter, r *http.Request) {
	user := caller(r).ID
	p, ok := s.writeListed(w, r, func(before time.Time, beforeID string, limit int) ([]store.ListedVideo, error) {
		return s.Store.SavedVideos(r.Context(), user, before, beforeID, limit)
	})
	if !ok {
		return
	}
	if r.URL.Query().Get("cursor") == "" {
		n := len(p.Items)
		if p.NextCursor != "" {
			var err error
			if n, err = s.Store.SavedVideoCount(r.Context(), user); err != nil {
				s.internal(w, r, err)
				return
			}
		}
		p.Total = &n
	}
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, p)
}

// putSavedVideo serves PUT /v1/videos/{id}/save (idempotent: the app replays it from
// its offline queue).
func (s *Server) putSavedVideo(w http.ResponseWriter, r *http.Request) {
	id, ok := videoParam(w, r)
	if !ok {
		return
	}
	if err := s.Store.SaveVideo(r.Context(), caller(r).ID, id); err != nil {
		if errors.Is(err, store.ErrNotFound) {
			writeErr(w, http.StatusNotFound, "not_found", "unknown video")
			return
		}
		s.internal(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// deleteSavedVideo serves DELETE /v1/videos/{id}/save (idempotent).
func (s *Server) deleteSavedVideo(w http.ResponseWriter, r *http.Request) {
	id, ok := videoParam(w, r)
	if !ok {
		return
	}
	if err := s.Store.UnsaveVideo(r.Context(), caller(r).ID, id); err != nil {
		s.internal(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// getWatchHistory serves GET /v1/me/history?cursor= (most recently watched first).
func (s *Server) getWatchHistory(w http.ResponseWriter, r *http.Request) {
	user := caller(r).ID
	p, ok := s.writeListed(w, r, func(before time.Time, beforeID string, limit int) ([]store.ListedVideo, error) {
		return s.Store.WatchHistory(r.Context(), user, before, beforeID, limit)
	})
	if !ok {
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, p)
}

// maxWatchTimeDays bounds GET /v1/me/watch-time.
const maxWatchTimeDays = 62

// getWatchTime serves GET /v1/me/watch-time?days=7&tz_offset=<minutes>: seconds watched
// on each of the learner's last `days` local days, oldest first, today last.
func (s *Server) getWatchTime(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	days := 7
	if raw := q.Get("days"); raw != "" {
		n, err := strconv.Atoi(raw)
		if err != nil || n < 1 || n > maxWatchTimeDays {
			writeErr(w, http.StatusBadRequest, "bad_days", "days must be 1 to 62")
			return
		}
		days = n
	}
	today, ok := learnerToday(w, q.Get("tz_offset"), time.Now())
	if !ok {
		return
	}
	out, err := s.Store.WatchTime(r.Context(), caller(r).ID, today.AddDate(0, 0, 1-days), today)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, map[string]any{"days": out})
}

// getChannelClips serves GET /v1/channels/{id}/clips?cursor= (newest video first, each
// video's clips in order).
func (s *Server) getChannelClips(w http.ResponseWriter, r *http.Request) {
	id, ok := channelParam(w, r)
	if !ok {
		return
	}
	page, err := s.Feed.ClipsOfChannel(r.Context(), caller(r).ID, id, clip(r.URL.Query().Get("cursor"), 200), pageSize)
	if err != nil {
		if errors.Is(err, feed.ErrBadCursor) {
			writeErr(w, http.StatusBadRequest, "bad_cursor", "invalid cursor")
			return
		}
		s.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, page)
}

// ChannelWord is a word on a channel page with its meaning in the learner's language
// (empty when the dictionary has no entry yet: tapping the word creates one).
type ChannelWord struct {
	Lemma   string `json:"lemma"`
	Meaning string `json:"meaning"`
}

const (
	channelWordsDefault = 6
	channelWordsMax     = 12
)

// getChannelWords serves GET /v1/channels/{id}/words?limit=6: words the channel's
// videos use often, suited to the learner's level, with meanings. Words that have a
// dictionary entry come first, so the chips rarely show without a translation.
func (s *Server) getChannelWords(w http.ResponseWriter, r *http.Request) {
	id, ok := channelParam(w, r)
	if !ok {
		return
	}
	limit := channelWordsDefault
	if raw := r.URL.Query().Get("limit"); raw != "" {
		n, err := strconv.Atoi(raw)
		if err != nil || n < 1 || n > channelWordsMax {
			writeErr(w, http.StatusBadRequest, "bad_limit", "limit must be 1 to 12")
			return
		}
		limit = n
	}
	u, err := s.userLevel(r)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	all, err := s.Store.ChannelVocab(r.Context(), id)
	if errors.Is(err, store.ErrNotFound) {
		writeErr(w, http.StatusNotFound, "not_found", "unknown channel")
		return
	}
	if err != nil {
		s.internal(w, r, err)
		return
	}
	cands := vocab.ForLevel(all, u.Level)
	if len(cands) > 3*limit {
		cands = cands[:3*limit]
	}
	lemmas := make([]string, len(cands))
	for i, c := range cands {
		lemmas[i] = c.Lemma
	}
	lang := u.NativeLang
	if lang == "" {
		lang = "vi"
	}
	meanings, err := s.Store.Meanings(r.Context(), lang, lemmas)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	out := make([]ChannelWord, 0, limit)
	for _, pass := range []bool{true, false} { // with a useful meaning first, then the rest
		for _, c := range cands {
			if len(out) == limit {
				break
			}
			if g := vocab.ChipGloss(c.Lemma, meanings[c.Lemma]); (g != "") == pass {
				out = append(out, ChannelWord{Lemma: c.Lemma, Meaning: g})
			}
		}
	}
	w.Header().Set("Cache-Control", "private, max-age=600")
	writeJSON(w, http.StatusOK, map[string]any{"words": out})
}

// channelLearners counts a channel's followers, cached for a few minutes (a page view
// must not count a popular channel's follows every time). 0 when unavailable.
func (s *Server) channelLearners(r *http.Request, channelID string) int64 {
	key := "chlearners:" + channelID
	if s.Redis != nil {
		if n, err := s.Redis.Get(r.Context(), key).Int64(); err == nil {
			return n
		}
	}
	n, err := s.Store.ChannelLearnerCount(r.Context(), channelID)
	if err != nil {
		s.Log.Warn("channel learner count", "err", err)
		return 0
	}
	if s.Redis != nil {
		_ = s.Redis.Set(r.Context(), key, n, 10*time.Minute).Err()
	}
	return n
}
