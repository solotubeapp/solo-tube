package notify

import (
	"context"
	"fmt"
	"hash/fnv"
	"io"
	"net/http"
	"net/url"
	"time"

	"golang.org/x/sync/errgroup"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// PollDue polls the RSS feeds of followed channels that are due. Polls are staggered
// per channel (stable jitter) so they spread over the interval instead of bursting.
func (s *Service) PollDue(ctx context.Context) error {
	if err := s.Store.SyncChannelFeeds(ctx); err != nil {
		return err
	}
	feeds, err := s.Store.DueRSSPolls(ctx, s.now(), 300)
	if err != nil {
		return err
	}
	g, gctx := errgroup.WithContext(ctx)
	g.SetLimit(8)
	for _, f := range feeds {
		g.Go(func() error { return s.pollOne(gctx, f) })
	}
	return g.Wait()
}

// pollOne fetches one feed with a conditional GET and ingests unseen uploads. Transport
// and HTTP errors only back the channel off; they never fail the whole run.
func (s *Service) pollOne(ctx context.Context, f store.ChannelFeed) error {
	now := s.now()
	etag, lastMod, failures := f.RSSETag, f.RSSLastModified, 0
	ids, status, newETag, newLastMod, err := s.fetchFeed(ctx, f)
	switch {
	case err != nil:
		failures = f.RSSFailures + 1
		s.Log.Warn("rss poll failed", "channel", f.ChannelID, "status", status, "err", err, "failures", failures)
	case status == http.StatusOK:
		etag, lastMod = newETag, newLastMod
		if len(ids) > 0 {
			if _, err := s.Ingest.IngestVideos(ctx, f.ChannelID, ids); err != nil {
				// Keep the old validators so the next poll sees these entries again.
				etag, lastMod, failures = f.RSSETag, f.RSSLastModified, f.RSSFailures+1
				s.Log.Warn("rss ingest failed", "channel", f.ChannelID, "err", err)
			}
		}
	}
	return s.Store.SaveRSSPoll(ctx, f.ChannelID, etag, lastMod, failures, now, s.nextPoll(f, now, failures))
}

func (s *Service) fetchFeed(ctx context.Context, f store.ChannelFeed) (ids []string, status int, etag, lastMod string, err error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, s.Cfg.FeedURL+"?channel_id="+url.QueryEscape(f.ChannelID), nil)
	if err != nil {
		return nil, 0, "", "", err
	}
	if f.RSSETag != "" {
		req.Header.Set("If-None-Match", f.RSSETag)
	}
	if f.RSSLastModified != "" {
		req.Header.Set("If-Modified-Since", f.RSSLastModified)
	}
	req.Header.Set("Accept", "application/atom+xml, application/xml;q=0.9")
	resp, err := s.http().Do(req)
	if err != nil {
		return nil, 0, "", "", err
	}
	defer resp.Body.Close()
	switch resp.StatusCode {
	case http.StatusNotModified:
		_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
		return nil, resp.StatusCode, "", "", nil
	case http.StatusOK:
	default:
		_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
		return nil, resp.StatusCode, "", "", fmt.Errorf("rss: HTTP %d", resp.StatusCode)
	}
	feed, err := ParseFeed(resp.Body)
	if err != nil {
		return nil, resp.StatusCode, "", "", err
	}
	return s.newEntries(feed, f.ChannelID), resp.StatusCode, resp.Header.Get("ETag"), resp.Header.Get("Last-Modified"), nil
}

// nextPoll: often while WebSub is not active for the channel, rarely (safety net) while
// it is; failures back off exponentially up to 12 hours. A stable per-channel jitter of
// up to a fifth of the interval spreads the load.
func (s *Service) nextPoll(f store.ChannelFeed, now time.Time, failures int) time.Time {
	interval := s.Cfg.RSSInterval
	if s.WebSubEnabled() && f.WebSubState == "active" && f.WebSubLeaseTill != nil && f.WebSubLeaseTill.After(now) {
		interval = s.Cfg.RSSSafetyInterval
	}
	for i := 0; i < failures && interval < 12*time.Hour; i++ {
		interval *= 2
	}
	interval = min(interval, 12*time.Hour)
	h := fnv.New32a()
	h.Write([]byte(f.ChannelID))
	jitter := time.Duration(int64(h.Sum32()) % max(1, int64(interval/5)))
	return now.Add(interval + jitter)
}
