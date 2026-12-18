package httpapi

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"sync"
	"time"

	"github.com/go-chi/chi/v5"

	"github.com/solotubeapp/solo-tube/backend/internal/seasonal"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// Seasonal themes (wave 3): GET /v1/config/theme returns the pack to show now (or
// null), GET /v1/config/theme/{pack}/playlist its themed playlist. Both are public and
// identical for everyone, so CDNs and the app cache them; ETags make revalidation cheap.

// themeBodyTTL is how long one API instance reuses the rendered theme config. Admin
// switches reach apps within this plus Cfg.ThemeMaxAge.
const themeBodyTTL = 30 * time.Second

// How often the app asks again (refresh_sec; it also asks on launch and when it comes
// back after themeResume, see the app's SeasonalThemeNotifier). While a pack shows, the
// kill switch must reach running apps quickly, and a 304 revalidation costs little;
// with nothing to show there is nothing to take back.
const (
	themeRefreshActive = 30 * 60
	themeRefreshIdle   = 6 * 3600
)

// themeStaleIfError is how long caches may keep serving the last answer while the API
// is down: an hour, so a pack switched off is not kept alive for a day by an outage.
const themeStaleIfError = 3600

// themePlaylistMax bounds a themed playlist.
const themePlaylistMax = 30

type themeCache struct {
	mu   sync.Mutex
	body []byte
	exp  time.Time
}

func (c *themeCache) get(now time.Time) []byte {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.body != nil && now.Before(c.exp) {
		return c.body
	}
	return nil
}

func (c *themeCache) put(b []byte, exp time.Time) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.body, c.exp = b, exp
}

func (c *themeCache) reset() { c.put(nil, time.Time{}) }

type themePlaylistInfo struct {
	Title    string `json:"title"`
	Subtitle string `json:"subtitle"`
	Count    int    `json:"count"`
}

type themePack struct {
	ID       string            `json:"id"`
	Name     string            `json:"name"`
	StartsAt time.Time         `json:"starts_at"`
	EndsAt   time.Time         `json:"ends_at"`
	Effect   string            `json:"effect"`
	Effects  bool              `json:"effects"` // false: show the pack without animations
	Forced   bool              `json:"forced,omitempty"`
	Dark     seasonal.Colors   `json:"dark"`
	Light    seasonal.Colors   `json:"light"`
	Playlist themePlaylistInfo `json:"playlist"`
}

type themeConfig struct {
	Pack *themePack `json:"pack"`
	// The app asks again after this many seconds (and on launch); it keeps the last
	// pack, shown only inside its window, if a request fails.
	RefreshSec int `json:"refresh_sec"`
}

// activeTheme decides the pack for now: nothing when switched off, the admin's forced
// pack while it lasts, else the pack whose date window contains now.
func (s *Server) activeTheme(ctx context.Context, now time.Time) (*themePack, error) {
	if !s.Cfg.SeasonalThemes {
		return nil, nil
	}
	cfg, err := s.Store.GetSeasonalConfig(ctx)
	if err != nil {
		return nil, err
	}
	if !cfg.Enabled {
		return nil, nil
	}
	var w seasonal.Window
	forced := false
	if cfg.ForcePack != nil && (cfg.ForceUntil == nil || now.Before(*cfg.ForceUntil)) {
		if _, ok := seasonal.Packs[*cfg.ForcePack]; ok {
			forced = true
			// An open-ended override is reported as a rolling two-day window (in whole
			// hours, so the body and its ETag stay stable between refreshes).
			end := now.Truncate(time.Hour).Add(48 * time.Hour)
			if cfg.ForceUntil != nil {
				end = *cfg.ForceUntil
			}
			w = seasonal.Window{Pack: *cfg.ForcePack, Start: cfg.UpdatedAt.Truncate(time.Second), End: end}
		}
	}
	if !forced {
		var ok bool
		if w, ok = seasonal.ActiveAt(now); !ok {
			return nil, nil
		}
	}
	p := seasonal.Packs[w.Pack]
	items, err := s.themePlaylist(ctx, p)
	if err != nil {
		return nil, err
	}
	return &themePack{
		ID: p.ID, Name: p.Name, StartsAt: w.Start.In(seasonal.ICT), EndsAt: w.End.In(seasonal.ICT), Effect: p.Effect,
		Effects: cfg.EffectsEnabled, Forced: forced, Dark: p.Dark, Light: p.Light,
		Playlist: themePlaylistInfo{Title: p.Playlist.Title, Subtitle: p.Playlist.Subtitle, Count: len(items)},
	}, nil
}

func (s *Server) getThemeConfig(w http.ResponseWriter, r *http.Request) {
	now := time.Now()
	body := s.theme.get(now)
	if body == nil {
		p, err := s.activeTheme(r.Context(), now)
		if err != nil {
			s.internal(w, r, err)
			return
		}
		refresh := themeRefreshIdle
		if p != nil {
			refresh = themeRefreshActive
		}
		body, _ = json.Marshal(themeConfig{Pack: p, RefreshSec: refresh})
		exp := now.Add(themeBodyTTL)
		if p != nil && p.EndsAt.Before(exp) {
			exp = p.EndsAt // never serve a pack past its window
		}
		s.theme.put(body, exp)
	}
	maxAge := int(s.Cfg.ThemeMaxAge.Seconds())
	if maxAge <= 0 {
		maxAge = 300
	}
	etag := fmt.Sprintf(`"t%x"`, fnv64(body))
	w.Header().Set("ETag", etag)
	// Short max-age so the kill switch propagates; stale-if-error keeps the last answer
	// through a short outage.
	w.Header().Set("Cache-Control", fmt.Sprintf("public, max-age=%d, stale-while-revalidate=60, stale-if-error=%d", maxAge, themeStaleIfError))
	if r.Header.Get("If-None-Match") == etag {
		w.WriteHeader(http.StatusNotModified)
		return
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	_, _ = w.Write(body)
}

// themePlaylist returns a pack's playlist: curated videos first, then ready videos
// tagged for the season. Cached in Redis (shared by every instance) for 10 minutes.
func (s *Server) themePlaylist(ctx context.Context, p seasonal.Pack) ([]store.VideoCard, error) {
	key := ThemePlaylistKey(p.ID)
	if b, err := s.Redis.Get(ctx, key).Bytes(); err == nil {
		var items []store.VideoCard
		if json.Unmarshal(b, &items) == nil {
			return items, nil
		}
	}
	ids, err := s.Store.SeasonalPlaylistIDs(ctx, p.ID)
	if err != nil {
		return nil, err
	}
	if len(ids) > themePlaylistMax {
		ids = ids[:themePlaylistMax]
	}
	items, err := s.Store.PublicCards(ctx, ids) // keeps only ready videos, in order
	if err != nil {
		return nil, err
	}
	if n := themePlaylistMax - len(items); n > 0 {
		more, err := s.Store.TaggedReadyVideoIDs(ctx, p.Playlist.Tags, ids, n)
		if err != nil {
			return nil, err
		}
		extra, err := s.Store.PublicCards(ctx, more)
		if err != nil {
			return nil, err
		}
		items = append(items, extra...)
	}
	if b, err := json.Marshal(items); err == nil {
		s.Redis.Set(ctx, key, b, 10*time.Minute)
	}
	return items, nil
}

// ThemePlaylistKey is the Redis key of a pack's cached playlist (stctl drops it after
// editing the playlist).
func ThemePlaylistKey(pack string) string { return "theme:pl:" + pack }

func (s *Server) getThemePlaylist(w http.ResponseWriter, r *http.Request) {
	p, ok := seasonal.Packs[chi.URLParam(r, "pack")]
	if !ok {
		writeErr(w, http.StatusNotFound, "not_found", "unknown theme pack")
		return
	}
	items, err := s.themePlaylist(r.Context(), p)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	b, _ := json.Marshal(map[string]any{"pack": p.ID, "title": p.Playlist.Title, "subtitle": p.Playlist.Subtitle, "items": items})
	s.writeCachedJSON(w, r, b)
}
