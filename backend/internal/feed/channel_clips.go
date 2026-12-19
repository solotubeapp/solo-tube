package feed

import (
	"context"

	"github.com/google/uuid"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// ClipsOfChannel pages through a channel's clips (Clips tab of a channel page): newest
// video first, each video's clips in playback order. Same cursor as ClipsFollowing.
func (s *Service) ClipsOfChannel(ctx context.Context, user uuid.UUID, channelID, cursor string, pageSize int) (ClipPage, error) {
	key, err := parseClipKey(cursor)
	if err != nil {
		return ClipPage{}, err
	}
	cards, err := s.Store.ChannelClips(ctx, user, channelID, key, pageSize+1)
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
