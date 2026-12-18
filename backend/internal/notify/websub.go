package notify

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha1" //nolint:gosec // WebSub hubs sign with SHA-1 (YouTube's hub only offers sha1)
	"crypto/sha256"
	"crypto/sha512"
	"encoding/hex"
	"errors"
	"fmt"
	"hash"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"golang.org/x/sync/errgroup"
)

// ErrBadSignature marks a hub notification whose HMAC does not match. The WebSub spec
// says to still answer 2xx (so a forger learns nothing) and drop the content.
var ErrBadSignature = errors.New("websub: bad signature")

// ErrBadFeed marks a correctly signed notification whose body is not a feed. Retrying
// would not help, so it is acknowledged and dropped too.
var ErrBadFeed = errors.New("websub: unreadable feed")

// TopicURL is the WebSub topic of a channel's uploads.
func TopicURL(channelID string) string {
	return "https://www.youtube.com/xml/feeds/videos.xml?channel_id=" + channelID
}

// ChannelSecret is the hub.secret of one channel: derived from the master secret, so a
// leaked channel secret reveals nothing about the others and nothing has to be stored.
func ChannelSecret(master []byte, channelID string) string {
	mac := hmac.New(sha256.New, master)
	mac.Write([]byte("websub:" + channelID))
	return hex.EncodeToString(mac.Sum(nil))
}

// VerifySignature checks an X-Hub-Signature header ("sha1=<hex>", or sha256/384/512)
// against the body, in constant time.
func VerifySignature(secret, header string, body []byte) bool {
	algo, sig, ok := strings.Cut(strings.TrimSpace(header), "=")
	if !ok {
		return false
	}
	var h func() hash.Hash
	switch strings.ToLower(algo) {
	case "sha1":
		h = sha1.New
	case "sha256":
		h = sha256.New
	case "sha384":
		h = sha512.New384
	case "sha512":
		h = sha512.New
	default:
		return false
	}
	want, err := hex.DecodeString(strings.ToLower(sig))
	if err != nil {
		return false
	}
	mac := hmac.New(h, []byte(secret))
	mac.Write(body)
	return hmac.Equal(mac.Sum(nil), want)
}

// WebSubEnabled reports whether WebSub is configured (public callback and secret).
func (s *Service) WebSubEnabled() bool { return s.Cfg.CallbackURL != "" && len(s.Cfg.Secret) > 0 }

func (s *Service) callback(channelID string) string {
	return s.Cfg.CallbackURL + "?channel_id=" + url.QueryEscape(channelID)
}

// Subscribe asks the hub to push a channel's uploads to us. The hub confirms
// asynchronously with a GET to the callback (see VerifyIntent).
func (s *Service) Subscribe(ctx context.Context, channelID string) error {
	form := url.Values{
		"hub.callback":      {s.callback(channelID)},
		"hub.mode":          {"subscribe"},
		"hub.topic":         {TopicURL(channelID)},
		"hub.verify":        {"async"},
		"hub.secret":        {ChannelSecret(s.Cfg.Secret, channelID)},
		"hub.lease_seconds": {strconv.Itoa(s.Cfg.LeaseSeconds)},
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, s.Cfg.HubURL, strings.NewReader(form.Encode()))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	resp, err := s.http().Do(req)
	if err != nil {
		return fmt.Errorf("websub subscribe %s: %w", channelID, err)
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
	if resp.StatusCode != http.StatusAccepted && resp.StatusCode != http.StatusNoContent {
		return fmt.Errorf("websub subscribe %s: HTTP %d: %s", channelID, resp.StatusCode, bytes.TrimSpace(body))
	}
	return nil
}

// RenewSubscriptions subscribes followed channels that have no WebSub lease or whose
// lease ends soon. Channels nobody follows any more are simply left to expire.
func (s *Service) RenewSubscriptions(ctx context.Context) error {
	if !s.WebSubEnabled() {
		return nil
	}
	if err := s.Store.SyncChannelFeeds(ctx); err != nil {
		return err
	}
	ids, err := s.Store.ChannelsToSubscribe(ctx, s.now(), s.Cfg.RenewBefore, s.Cfg.RetryAfter, 500)
	if err != nil {
		return err
	}
	g, gctx := errgroup.WithContext(ctx)
	g.SetLimit(4)
	for _, id := range ids {
		g.Go(func() error {
			if err := s.Subscribe(gctx, id); err != nil {
				s.Log.Warn("websub subscribe failed", "channel", id, "err", err)
				// Still stamp the request so the channel waits RetryAfter; RSS covers it meanwhile.
			}
			return s.Store.MarkWebSubRequested(gctx, id, s.now())
		})
	}
	if err := g.Wait(); err != nil {
		return err
	}
	if len(ids) > 0 {
		s.Log.Info("websub subscriptions requested", "channels", len(ids))
	}
	return nil
}

// VerifyIntent answers the hub's verification GET. It returns the body to echo (the
// challenge) and the HTTP status: 404 refuses a subscription we did not ask for.
func (s *Service) VerifyIntent(ctx context.Context, q url.Values) (string, int, error) {
	channelID := q.Get("channel_id")
	if !reChannelID.MatchString(channelID) || q.Get("hub.topic") != TopicURL(channelID) {
		return "", http.StatusNotFound, nil
	}
	challenge := q.Get("hub.challenge")
	switch q.Get("hub.mode") {
	case "subscribe":
		if challenge == "" || len(challenge) > 1024 {
			return "", http.StatusBadRequest, nil
		}
		wants, err := s.Store.WantsWebSub(ctx, channelID)
		if err != nil {
			return "", 0, err
		}
		if !wants {
			return "", http.StatusNotFound, nil
		}
		lease, err := strconv.Atoi(q.Get("hub.lease_seconds"))
		if err != nil || lease <= 0 {
			lease = s.Cfg.LeaseSeconds
		}
		until := s.now().Add(time.Duration(lease) * time.Second)
		if err := s.Store.SetWebSubState(ctx, channelID, "active", &until); err != nil {
			return "", 0, err
		}
		return challenge, http.StatusOK, nil
	case "unsubscribe":
		wants, err := s.Store.WantsWebSub(ctx, channelID)
		if err != nil {
			return "", 0, err
		}
		if wants {
			return "", http.StatusNotFound, nil // we still want this one
		}
		if err := s.Store.SetWebSubState(ctx, channelID, "expired", nil); err != nil {
			return "", 0, err
		}
		return challenge, http.StatusOK, nil
	case "denied":
		if err := s.Store.SetWebSubState(ctx, channelID, "denied", nil); err != nil {
			return "", 0, err
		}
		return "", http.StatusOK, nil
	}
	return "", http.StatusBadRequest, nil
}

// HandlePush processes a hub notification: verify the HMAC, then queue the channel's new
// uploads for ingestion. Returns ErrBadSignature for a forged or corrupted body.
func (s *Service) HandlePush(ctx context.Context, channelID, signature string, body []byte) (int, error) {
	if !reChannelID.MatchString(channelID) || !VerifySignature(ChannelSecret(s.Cfg.Secret, channelID), signature, body) {
		return 0, ErrBadSignature
	}
	f, err := ParseFeed(bytes.NewReader(body))
	if err != nil {
		return 0, fmt.Errorf("%w: %v", ErrBadFeed, err)
	}
	ids := s.newEntries(f, channelID)
	if err := s.Store.MarkWebSubPush(ctx, channelID, s.now()); err != nil {
		return 0, err
	}
	if len(ids) == 0 {
		return 0, nil
	}
	return len(ids), s.EnqueueIngest(ctx, channelID, ids)
}

// newEntries keeps the feed entries of channelID that may be new uploads: not Shorts,
// and published recently (an edit of an old video also triggers a push).
func (s *Service) newEntries(f Feed, channelID string) []string {
	var ids []string
	cutoff := s.now().Add(-s.Cfg.FeedMaxAge)
	for _, e := range f.Entries {
		if e.ChannelID != channelID || e.Short || (!e.Published.IsZero() && e.Published.Before(cutoff)) {
			continue
		}
		ids = append(ids, e.VideoID)
	}
	return ids
}
