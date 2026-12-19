package httpapi

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"regexp"
	"time"

	"github.com/go-chi/chi/v5"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// Public catalog reads for the web site (wave 4): the Next.js server renders video,
// channel and topic pages and the sitemap from these. No auth, no user data, cacheable
// by the CDN (ETag + Cache-Control from writeCachedJSON).

const (
	publicListSize  = 48
	sitemapMaxVideo = 45000 // a sitemap file holds 50,000 URLs; leave room for channels, topics and pages
	sitemapCacheKey = "seo:sitemap:v1"
	sitemapCacheTTL = 30 * time.Minute
)

var reTopicSlug = regexp.MustCompile(`^[a-z0-9-]{1,40}$`)

// publicCard is store.VideoCard without the caller's progress.
type publicCard struct {
	ID           string           `json:"id"`
	Title        string           `json:"title"`
	ThumbnailURL string           `json:"thumbnail_url"`
	DurationSec  int              `json:"duration_sec"`
	PublishedAt  time.Time        `json:"published_at"`
	Level        float32          `json:"level"`
	CEFR         string           `json:"cefr"`
	TopicIDs     []int16          `json:"topic_ids"`
	Channel      store.ChannelRef `json:"channel"`
}

func toPublicCard(c store.VideoCard) publicCard {
	ids := c.TopicIDs
	if ids == nil {
		ids = []int16{}
	}
	return publicCard{ID: c.ID, Title: c.Title, ThumbnailURL: c.ThumbnailURL, DurationSec: c.DurationSec,
		PublishedAt: c.PublishedAt, Level: c.Level, CEFR: c.CEFR, TopicIDs: ids, Channel: c.Channel}
}

func toPublicCards(cs []store.VideoCard) []publicCard {
	out := make([]publicCard, len(cs))
	for i, c := range cs {
		out[i] = toPublicCard(c)
	}
	return out
}

// publicChannel is store.ChannelSummary without the caller's follow state.
type publicChannel struct {
	ID              string     `json:"id"`
	Title           string     `json:"title"`
	Handle          *string    `json:"handle"`
	ThumbnailURL    string     `json:"thumbnail_url"`
	Description     string     `json:"description"`
	SubscriberCount int64      `json:"subscriber_count"`
	VideoCount      int        `json:"video_count"`
	LevelMin        float32    `json:"level_min"`
	LevelMax        float32    `json:"level_max"`
	TopicID         *int16     `json:"topic_id"`
	LatestVideoAt   *time.Time `json:"latest_video_at"`
}

func (s *Server) writePublic(w http.ResponseWriter, r *http.Request, v any) {
	b, err := json.Marshal(v)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	s.writeCachedJSON(w, r, b)
}

// getPublicVideo: GET /v1/public/videos/{id}
func (s *Server) getPublicVideo(w http.ResponseWriter, r *http.Request) {
	id, ok := videoParam(w, r)
	if !ok {
		return
	}
	d, err := s.Store.PublicVideoDetail(r.Context(), id)
	if errors.Is(err, store.ErrNotFound) {
		writeErr(w, http.StatusNotFound, "not_found", "video not available")
		return
	}
	if err != nil {
		s.internal(w, r, err)
		return
	}
	langs := d.Languages // never nil: the store reads an empty array as []
	s.writePublic(w, r, map[string]any{"video": struct {
		publicCard
		Description string     `json:"description"`
		ViewCount   int64      `json:"view_count"`
		Languages   []string   `json:"subtitle_languages"`
		CueCount    int        `json:"cue_count"`
		ReadyAt     *time.Time `json:"ready_at"`
	}{toPublicCard(d.VideoCard), d.Description, d.ViewCount, langs, d.CueCount, d.ReadyAt}})
}

// getPublicChannel: GET /v1/public/channels/{id} (the channel and its latest videos).
func (s *Server) getPublicChannel(w http.ResponseWriter, r *http.Request) {
	id, ok := channelParam(w, r)
	if !ok {
		return
	}
	c, err := s.Store.PublicChannelPage(r.Context(), id)
	if errors.Is(err, store.ErrNotFound) {
		writeErr(w, http.StatusNotFound, "not_found", "unknown channel")
		return
	}
	if err != nil {
		s.internal(w, r, err)
		return
	}
	videos, err := s.Store.PublicChannelVideos(r.Context(), id, publicListSize)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	s.writePublic(w, r, map[string]any{
		"channel": publicChannel{ID: c.ID, Title: c.Title, Handle: c.Handle, ThumbnailURL: c.ThumbnailURL, Description: c.Description,
			SubscriberCount: c.SubscriberCount, VideoCount: c.VideoCount, LevelMin: c.LevelMin, LevelMax: c.LevelMax,
			TopicID: c.TopicID, LatestVideoAt: c.LatestVideoAt},
		"videos": toPublicCards(videos),
	})
}

// getPublicTopic: GET /v1/public/topics/{slug} (the topic and its most popular videos).
func (s *Server) getPublicTopic(w http.ResponseWriter, r *http.Request) {
	slug := chi.URLParam(r, "slug")
	if !reTopicSlug.MatchString(slug) {
		writeErr(w, http.StatusBadRequest, "bad_topic", "invalid topic")
		return
	}
	t, err := s.Store.TopicBySlug(r.Context(), slug)
	if errors.Is(err, store.ErrNotFound) {
		writeErr(w, http.StatusNotFound, "not_found", "unknown topic")
		return
	}
	if err != nil {
		s.internal(w, r, err)
		return
	}
	videos, err := s.Store.TopicVideos(r.Context(), t.ID, publicListSize)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	s.writePublic(w, r, map[string]any{"topic": t, "videos": toPublicCards(videos)})
}

// getPublicSitemap: GET /v1/public/sitemap (video, channel and topic ids for sitemap.xml).
// The list scans every ready video, so it is cached in Redis for sitemapCacheTTL.
func (s *Server) getPublicSitemap(w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()
	if b, err := s.Redis.Get(ctx, sitemapCacheKey).Bytes(); err == nil {
		s.writeCachedJSON(w, r, b)
		return
	}
	b, err := s.buildSitemap(ctx)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	_ = s.Redis.Set(ctx, sitemapCacheKey, b, sitemapCacheTTL).Err()
	s.writeCachedJSON(w, r, b)
}

func (s *Server) buildSitemap(ctx context.Context) ([]byte, error) {
	videos, err := s.Store.SitemapVideos(ctx, sitemapMaxVideo)
	if err != nil {
		return nil, err
	}
	topics, err := s.Store.Topics(ctx)
	if err != nil {
		return nil, err
	}
	type channelEntry struct {
		ID        string    `json:"id"`
		UpdatedAt time.Time `json:"updated_at"`
	}
	seen := map[string]int{}
	channels := []channelEntry{}
	for _, v := range videos {
		if i, ok := seen[v.ChannelID]; ok {
			if v.UpdatedAt.After(channels[i].UpdatedAt) {
				channels[i].UpdatedAt = v.UpdatedAt
			}
			continue
		}
		seen[v.ChannelID] = len(channels)
		channels = append(channels, channelEntry{v.ChannelID, v.UpdatedAt})
	}
	slugs := make([]string, len(topics))
	for i, t := range topics {
		slugs[i] = t.Slug
	}
	// videos is [] when there are none (pgx.CollectRows), so the JSON never has null.
	return json.Marshal(map[string]any{"videos": videos, "channels": channels, "topics": slugs})
}
