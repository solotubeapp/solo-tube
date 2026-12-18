package pipeline

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/hibiken/asynq"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/youtube"
)

// Task names of the catalog upkeep jobs defined here.
const (
	TaskRefreshMetadata = "catalog:refresh_metadata"
	// metadataMaxAge stays under the 30 days the YouTube API terms allow for stored data.
	metadataMaxAge    = 25 * 24 * time.Hour
	metadataBatch     = 2000 // videos refreshed per run (40 API units)
	newUploadMaxAge   = 7 * 24 * time.Hour
	newUploadPriority = 100
)

// IngestVideos adds videos that a channel feed (WebSub push or RSS) announced. Each
// one goes through the same rules as a crawl: metadata from the Data API, eligibility
// (no Shorts, live streams, kids content, wrong length or language), then a fresh
// upload jumps to the front of the audio queue. Videos already in the catalog and
// channels that are not in it are skipped. Returns how many were queued.
func (p *Pipeline) IngestVideos(ctx context.Context, channelID string, ids []string) (int, error) {
	if len(ids) == 0 {
		return 0, nil
	}
	ch, err := p.Store.GetChannel(ctx, channelID)
	if errors.Is(err, store.ErrNotFound) {
		return 0, nil
	}
	if err != nil {
		return 0, err
	}
	if ch.Status != "active" {
		return 0, nil
	}
	known, err := p.Store.KnownVideoIDs(ctx, ids)
	if err != nil {
		return 0, err
	}
	var fresh []string
	for _, id := range ids {
		if !known[id] {
			fresh = append(fresh, id)
		}
	}
	if len(fresh) == 0 {
		return 0, nil
	}
	vids, err := p.YT.Videos(ctx, fresh)
	if err != nil {
		return 0, err
	}
	maxDur := time.Duration(ch.MaxDurationSec) * time.Second
	queued := 0
	for _, v := range vids {
		if v.ChannelID != "" && v.ChannelID != channelID {
			continue // a feed may only add videos of its own channel
		}
		ok, reason := youtube.Eligibility(v, maxDur)
		status := "discovered"
		if !ok {
			status = "rejected"
		}
		inserted, err := p.Store.UpsertVideoMeta(ctx, store.VideoMeta{
			ID: v.ID, ChannelID: channelID, Title: v.Title, Description: v.Description, ThumbnailURL: v.ThumbnailURL,
			PublishedAt: v.PublishedAt, DurationSec: int(v.Duration.Seconds()), ViewCount: v.Views, LikeCount: v.Likes,
		}, status, reason)
		if err != nil {
			return queued, err
		}
		if inserted && ok && time.Since(v.PublishedAt) < newUploadMaxAge {
			if err := p.Store.QueueVideo(ctx, v.ID, newUploadPriority); err != nil {
				return queued, err
			}
			queued++
		}
	}
	if queued > 0 {
		p.Log.Info("new uploads queued", "channel", channelID, "queued", queued)
	}
	return queued, nil
}

// RefreshStaleMetadata re-reads YouTube metadata of catalog videos not refreshed for
// metadataMaxAge. Videos that are gone, private or no longer embeddable are hidden.
func (p *Pipeline) RefreshStaleMetadata(ctx context.Context) error {
	ids, err := p.Store.StaleVideoIDs(ctx, time.Now(), metadataMaxAge, metadataBatch)
	if err != nil || len(ids) == 0 {
		return err
	}
	vids, err := p.YT.Videos(ctx, ids)
	if err != nil {
		return err
	}
	seen := make(map[string]bool, len(vids))
	for _, v := range vids {
		seen[v.ID] = true
		if _, err := p.Store.UpsertVideoMeta(ctx, store.VideoMeta{
			ID: v.ID, ChannelID: v.ChannelID, Title: v.Title, Description: v.Description, ThumbnailURL: v.ThumbnailURL,
			PublishedAt: v.PublishedAt, DurationSec: int(v.Duration.Seconds()), ViewCount: v.Views, LikeCount: v.Likes,
		}, "discovered", ""); err != nil {
			return err
		}
		if (v.PrivacyStatus != "" && v.PrivacyStatus != "public") || !v.Embeddable {
			if err := p.Store.SetVideoStatus(ctx, v.ID, "hidden", "no longer public or embeddable on YouTube"); err != nil {
				return err
			}
		}
	}
	hidden := 0
	for _, id := range ids {
		if !seen[id] {
			if err := p.Store.SetVideoStatus(ctx, id, "hidden", "removed from YouTube"); err != nil {
				return err
			}
			hidden++
		}
	}
	p.Log.Info("metadata refreshed", "videos", len(vids), "hidden", hidden)
	return nil
}

// RegisterCatalogUpkeep attaches the catalog upkeep handlers to an Asynq mux.
func (p *Pipeline) RegisterCatalogUpkeep(mux *asynq.ServeMux) {
	mux.HandleFunc(TaskRefreshMetadata, func(ctx context.Context, _ *asynq.Task) error {
		if err := p.RefreshStaleMetadata(ctx); err != nil {
			return fmt.Errorf("refresh metadata: %w", err)
		}
		return nil
	})
}
