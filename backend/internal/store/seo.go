package store

import (
	"context"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

// Public, user-independent catalog reads for the web site (server-rendered SEO pages and
// the sitemap). They pass uuid.Nil as the user, so progress and follow fields are zero.

// TopicBySlug loads one active topic by its URL slug (a retired topic is not found).
func (s *Store) TopicBySlug(ctx context.Context, slug string) (Topic, error) {
	var t Topic
	err := s.Pool.QueryRow(ctx, `SELECT id, slug, name FROM topics WHERE slug = $1 AND retired_at IS NULL`, slug).Scan(&t.ID, &t.Slug, &t.Name)
	return t, notFound(err)
}

// TopicVideos lists a topic's ready videos from active channels, most popular first
// (video_topics_topic_idx narrows to the topic before the join).
func (s *Store) TopicVideos(ctx context.Context, topicID int16, limit int) ([]VideoCard, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT `+cardColumns+`
		FROM video_topics vt
		JOIN videos v ON v.id = vt.video_id AND v.status = 'ready'
		JOIN channels c ON c.id = v.channel_id AND c.status = 'active'
		LEFT JOIN watch_progress wp ON wp.user_id = $1 AND wp.video_id = v.id
		WHERE vt.topic_id = $2
		ORDER BY v.popularity DESC, v.published_at DESC, v.id
		LIMIT $3`, uuid.Nil, topicID, limit)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, scanCard)
}

// PublicChannelPage is ChannelPage without a user.
func (s *Store) PublicChannelPage(ctx context.Context, id string) (ChannelSummary, error) {
	return s.ChannelPage(ctx, uuid.Nil, id)
}

// PublicVideoDetail is GetVideoDetail without a user. Videos of removed or paused
// channels are hidden from the public site.
func (s *Store) PublicVideoDetail(ctx context.Context, id string) (VideoDetail, error) {
	d, err := s.GetVideoDetail(ctx, uuid.Nil, id)
	if err != nil {
		return d, err
	}
	var active bool
	if err := s.Pool.QueryRow(ctx, `SELECT status = 'active' FROM channels WHERE id = $1`, d.Channel.ID).Scan(&active); err != nil {
		return d, notFound(err)
	}
	if !active {
		return VideoDetail{}, ErrNotFound
	}
	return d, nil
}

// PublicChannelVideos lists a channel's ready videos, newest first, without a user.
func (s *Store) PublicChannelVideos(ctx context.Context, channelID string, limit int) ([]VideoCard, error) {
	return s.ChannelVideos(ctx, uuid.Nil, channelID, SortLatest, time.Time{}, 0, "", limit)
}

// SitemapVideo is one video URL in the sitemap.
type SitemapVideo struct {
	ID        string    `json:"id"`
	ChannelID string    `json:"channel_id"`
	UpdatedAt time.Time `json:"updated_at"`
}

// SitemapVideos lists ready videos of active channels, most recently published to the
// app first (videos_ready_at_idx), capped at limit (a sitemap file holds 50,000 URLs).
func (s *Store) SitemapVideos(ctx context.Context, limit int) ([]SitemapVideo, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT v.id, v.channel_id, GREATEST(COALESCE(v.ready_at, v.updated_at), v.updated_at)
		FROM videos v JOIN channels c ON c.id = v.channel_id AND c.status = 'active'
		WHERE v.status = 'ready'
		ORDER BY v.ready_at DESC NULLS LAST, v.id
		LIMIT $1`, limit)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (SitemapVideo, error) {
		var v SitemapVideo
		err := r.Scan(&v.ID, &v.ChannelID, &v.UpdatedAt)
		return v, err
	})
}
