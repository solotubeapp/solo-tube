package httpapi

import (
	"encoding/base64"
	"encoding/json"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// ---------------------------------------------------------------- search

// searchCursor is the keyset position of the last result of a page.
type searchCursor struct {
	Score float64 `json:"s"`
	ID    string  `json:"i"`
	Mode  int     `json:"m,omitempty"` // store.TSQueryMode the first page settled on
}

func encodeSearchCursor(c searchCursor) string {
	b, _ := json.Marshal(c)
	return base64.RawURLEncoding.EncodeToString(b)
}

func decodeSearchCursor(s string) (searchCursor, bool) {
	var c searchCursor
	b, err := base64.RawURLEncoding.DecodeString(s)
	if err != nil || json.Unmarshal(b, &c) != nil || c.ID == "" || len(c.ID) > 64 || (c.Mode != 0 && c.Mode != 1) {
		return c, false
	}
	return c, true
}

const (
	searchChannelsOnAll = 3   // channel cards above the videos on the "All" tab
	searchLevelBand     = 1.5 // "My level": ±1.5 around the learner's level
	maxQueryLen         = 120
)

type searchResponse struct {
	Query      string                 `json:"query"`
	Match      string                 `json:"match"` // all | any (fallback when no video has every word)
	Videos     []store.VideoCard      `json:"videos"`
	Channels   []store.ChannelSummary `json:"channels"`
	NextCursor string                 `json:"next_cursor,omitempty"`
}

// search: GET /v1/search?q=&type=all|videos|channels&level=mine&topic=&cursor=
func (s *Server) search(w http.ResponseWriter, r *http.Request) {
	qv := r.URL.Query()
	q := strings.TrimSpace(clip(qv.Get("q"), maxQueryLen))
	kind := qv.Get("type")
	if kind == "" {
		kind = "all"
	}
	if kind != "all" && kind != "videos" && kind != "channels" {
		writeErr(w, http.StatusBadRequest, "bad_type", "type must be all, videos or channels")
		return
	}
	var topic int16
	if t := qv.Get("topic"); t != "" {
		n, err := strconv.Atoi(t)
		if err != nil || n < 1 || n > store.MaxTopicID || !store.ActiveTopic(int16(n)) { // retired topics are gone
			writeErr(w, http.StatusBadRequest, "bad_topic", "unknown topic")
			return
		}
		topic = int16(n)
	}
	var cur *searchCursor
	if c := qv.Get("cursor"); c != "" {
		dc, ok := decodeSearchCursor(clip(c, 300))
		if !ok {
			writeErr(w, http.StatusBadRequest, "bad_cursor", "invalid cursor")
			return
		}
		cur = &dc
	}
	resp := searchResponse{Query: q, Match: "all", Videos: []store.VideoCard{}, Channels: []store.ChannelSummary{}}
	words := store.QueryWords(q)
	if len(words) == 0 && topic == 0 {
		writeJSON(w, http.StatusOK, resp)
		return
	}
	c := caller(r)
	u, err := s.userLevel(r)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	mode := store.MatchAll
	if cur != nil {
		mode = store.TSQueryMode(cur.Mode)
	}
	var afterScore *float64
	afterID := ""
	if cur != nil {
		afterScore, afterID = &cur.Score, cur.ID
	}

	if kind == "channels" {
		if len(words) == 0 {
			writeJSON(w, http.StatusOK, resp)
			return
		}
		chs, err := s.Store.SearchChannels(r.Context(), c.ID, store.BuildTSQuery(q, mode, ""), afterScore, afterID, pageSize+1)
		if err != nil {
			s.internal(w, r, err)
			return
		}
		if len(chs) > pageSize {
			chs = chs[:pageSize]
			last := chs[len(chs)-1]
			resp.NextCursor = encodeSearchCursor(searchCursor{Score: last.Score, ID: last.ID, Mode: int(mode)})
		}
		resp.Channels = chs
		writeJSON(w, http.StatusOK, resp)
		return
	}

	params := store.SearchParams{Topic: topic, Level: u.Level, AfterScore: afterScore, AfterID: afterID, Limit: pageSize + 1}
	if qv.Get("level") == "mine" {
		params.LevelBand = searchLevelBand
	}
	params.TSQuery = store.BuildTSQuery(q, mode, "")
	hits, err := s.Store.SearchVideos(r.Context(), c.ID, params)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	// Nothing has every word: fall back to any word on the first page (the cursor
	// carries the mode, so later pages stay consistent).
	if cur == nil && len(hits) == 0 && len(words) > 1 {
		mode = store.MatchAny
		params.TSQuery = store.BuildTSQuery(q, mode, "")
		if hits, err = s.Store.SearchVideos(r.Context(), c.ID, params); err != nil {
			s.internal(w, r, err)
			return
		}
	}
	if mode == store.MatchAny {
		resp.Match = "any"
	}
	if len(hits) > pageSize {
		hits = hits[:pageSize]
		last := hits[len(hits)-1]
		resp.NextCursor = encodeSearchCursor(searchCursor{Score: last.Score, ID: last.ID, Mode: int(mode)})
	}
	ids := make([]string, len(hits))
	for i, h := range hits {
		ids[i] = h.ID
	}
	if resp.Videos, err = s.Store.CardsByIDs(r.Context(), c.ID, ids); err != nil {
		s.internal(w, r, err)
		return
	}
	if kind == "all" && cur == nil && len(words) > 0 {
		chs, err := s.Store.SearchChannels(r.Context(), c.ID, store.BuildTSQuery(q, mode, ""), nil, "", searchChannelsOnAll)
		if err != nil {
			s.internal(w, r, err)
			return
		}
		resp.Channels = chs
	}
	writeJSON(w, http.StatusOK, resp)
}

// searchSuggest: GET /v1/search/suggest?q= — typeahead over titles. The answer does not
// depend on the user, so it is cached in Redis per normalised prefix.
func (s *Server) searchSuggest(w http.ResponseWriter, r *http.Request) {
	words := store.SuggestQuery(clip(r.URL.Query().Get("q"), maxQueryLen))
	if len(words) == 0 {
		writeJSON(w, http.StatusOK, map[string]any{"suggestions": []store.Suggestion{}})
		return
	}
	norm := strings.Join(words, " ")
	key := "sugg:v1:" + norm
	w.Header().Set("Cache-Control", "private, max-age=60")
	if b, err := s.Redis.Get(r.Context(), key).Bytes(); err == nil {
		w.Header().Set("Content-Type", "application/json; charset=utf-8")
		_, _ = w.Write(b)
		return
	}
	sugg, err := s.Store.Suggest(r.Context(), store.BuildTSQuery(norm, store.MatchAll, "A"), 7)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	b, _ := json.Marshal(map[string]any{"suggestions": sugg})
	_ = s.Redis.Set(r.Context(), key, b, 10*time.Minute).Err()
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	_, _ = w.Write(b)
}
