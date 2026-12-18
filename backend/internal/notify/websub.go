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

// CallbackToken authenticates the hub's calls to a channel's callback URL: only the hub
// (which got the URL from us) and we know it, so nobody else can confirm, deny or push
// for a channel. It is stable per channel: a hub keys subscriptions by callback URL, so a
// URL that changed with every renewal would leave the previous subscription running
// in parallel until its lease ran out.
func CallbackToken(master []byte, channelID string) string {
	mac := hmac.New(sha256.New, master)
	mac.Write([]byte("websub-callback:" + channelID))
	return hex.EncodeToString(mac.Sum(nil))[:32]
}

// VerifyToken binds the hub's verification to one subscription request: hubs that
// implement hub.verify_token echo it back, and it must then match the pending request.
func VerifyToken(master []byte, channelID string, requestedAt time.Time) string {
	mac := hmac.New(sha256.New, master)
	mac.Write([]byte("websub-verify:" + channelID + ":" + strconv.FormatInt(requestedAt.UnixMicro(), 10)))
	return hex.EncodeToString(mac.Sum(nil))[:32]
}

func (s *Service) callback(channelID string) string {
	return s.Cfg.CallbackURL + "?channel_id=" + url.QueryEscape(channelID) + "&token=" + CallbackToken(s.Cfg.Secret, channelID)
}

// validCallback checks the channel id and callback token of a hub call.
func (s *Service) validCallback(q url.Values) (string, bool) {
	channelID := q.Get("channel_id")
	if !reChannelID.MatchString(channelID) {
		return "", false
	}
	want := CallbackToken(s.Cfg.Secret, channelID)
	return channelID, hmac.Equal([]byte(q.Get("token")), []byte(want))
}

// Subscribe asks the hub to push a channel's uploads to us. The hub confirms
// asynchronously with a GET to the callback (see VerifyIntent); requestedAt identifies
// this request (MarkWebSubRequested must have stored it before).
func (s *Service) Subscribe(ctx context.Context, channelID string, requestedAt time.Time) error {
	form := url.Values{
		"hub.callback":      {s.callback(channelID)},
		"hub.mode":          {"subscribe"},
		"hub.topic":         {TopicURL(channelID)},
		"hub.verify":        {"async"},
		"hub.verify_token":  {VerifyToken(s.Cfg.Secret, channelID, requestedAt)},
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
			// Stamp the request first: the hub may verify before its POST even returns.
			// A failed request keeps the stamp, so the channel waits RetryAfter (RSS covers
			// it meanwhile). Postgres keeps microseconds: the stamp must survive the round trip.
			at := s.now().Truncate(time.Microsecond)
			if err := s.Store.MarkWebSubRequested(gctx, id, at); err != nil {
				return err
			}
			if err := s.Subscribe(gctx, id, at); err != nil {
				s.Log.Warn("websub subscribe failed", "channel", id, "err", err)
			}
			return nil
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
// challenge) and the HTTP status: 404 refuses anything that is not the answer to a
// subscription request we sent (wrong callback token, no request pending within
// Cfg.VerifyWindow, already verified, or a verify token of another request).
// We never ask to unsubscribe (unfollowed channels are left to expire), so unsubscribe
// checks are always refused.
func (s *Service) VerifyIntent(ctx context.Context, q url.Values) (string, int, error) {
	channelID, ok := s.validCallback(q)
	if !ok || q.Get("hub.topic") != TopicURL(channelID) {
		return "", http.StatusNotFound, nil
	}
	mode := q.Get("hub.mode")
	challenge := q.Get("hub.challenge")
	switch mode {
	case "subscribe":
		if challenge == "" || len(challenge) > 1024 {
			return "", http.StatusBadRequest, nil
		}
	case "denied":
	case "unsubscribe":
		return "", http.StatusNotFound, nil
	default:
		return "", http.StatusBadRequest, nil
	}
	now := s.now()
	requestedAt, pending, err := s.Store.PendingWebSubRequest(ctx, channelID, now, s.verifyWindow())
	if err != nil {
		return "", 0, err
	}
	if !pending {
		return "", http.StatusNotFound, nil
	}
	if vt := q.Get("hub.verify_token"); vt != "" &&
		!hmac.Equal([]byte(vt), []byte(VerifyToken(s.Cfg.Secret, channelID, requestedAt))) {
		return "", http.StatusNotFound, nil
	}
	if mode == "denied" {
		if _, err := s.Store.ConfirmWebSubRequest(ctx, channelID, requestedAt, now, "denied", nil); err != nil {
			return "", 0, err
		}
		return "", http.StatusOK, nil
	}
	wants, err := s.Store.WantsWebSub(ctx, channelID)
	if err != nil {
		return "", 0, err
	}
	if !wants {
		return "", http.StatusNotFound, nil // unfollowed since we asked
	}
	until := now.Add(time.Duration(s.leaseSeconds(q.Get("hub.lease_seconds"))) * time.Second)
	confirmed, err := s.Store.ConfirmWebSubRequest(ctx, channelID, requestedAt, now, "active", &until)
	if err != nil {
		return "", 0, err
	}
	if !confirmed {
		return "", http.StatusNotFound, nil // a concurrent duplicate used the request up
	}
	return challenge, http.StatusOK, nil
}

// leaseSeconds is the lease the hub granted, never longer than the one we asked for
// (a hub may shorten it, not extend it). A missing or malformed value means ours.
func (s *Service) leaseSeconds(v string) int {
	lease, err := strconv.Atoi(v)
	if err != nil || lease <= 0 || lease > s.Cfg.LeaseSeconds {
		return s.Cfg.LeaseSeconds
	}
	return lease
}

func (s *Service) verifyWindow() time.Duration {
	if s.Cfg.VerifyWindow > 0 {
		return s.Cfg.VerifyWindow
	}
	return time.Hour
}

// HandlePush processes a hub notification: check the callback token and the HMAC, then
// queue the channel's new uploads for ingestion. Returns ErrBadSignature for a forged or
// corrupted body.
func (s *Service) HandlePush(ctx context.Context, q url.Values, signature string, body []byte) (int, error) {
	channelID, ok := s.validCallback(q)
	if !ok || !VerifySignature(ChannelSecret(s.Cfg.Secret, channelID), signature, body) {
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
