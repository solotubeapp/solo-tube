package httpapi

import (
	"errors"
	"io"
	"net/http"
	"strconv"
	"time"

	"github.com/go-chi/chi/v5"

	"github.com/solotubeapp/solo-tube/backend/internal/notify"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// ---------------------------------------------------------------- channels

func channelParam(w http.ResponseWriter, r *http.Request) (string, bool) {
	id := chi.URLParam(r, "id")
	if !reChannelID.MatchString(id) {
		writeErr(w, http.StatusBadRequest, "bad_channel_id", "invalid channel id")
		return "", false
	}
	return id, true
}

// getChannel: GET /v1/channels/{id}
func (s *Server) getChannel(w http.ResponseWriter, r *http.Request) {
	id, ok := channelParam(w, r)
	if !ok {
		return
	}
	c, err := s.Store.ChannelPage(r.Context(), caller(r).ID, id)
	if errors.Is(err, store.ErrNotFound) {
		writeErr(w, http.StatusNotFound, "not_found", "unknown channel")
		return
	}
	if err != nil {
		s.internal(w, r, err)
		return
	}
	c.LearnerCount = s.channelLearners(r, id) // Profile & Channel (wave 2, profile.go)
	writeJSON(w, http.StatusOK, c)
}

// getChannelVideos: GET /v1/channels/{id}/videos?sort=latest|easiest&cursor=
// The cursor is "<sort key>~<video id>" (RFC 3339 time or level).
func (s *Server) getChannelVideos(w http.ResponseWriter, r *http.Request) {
	id, ok := channelParam(w, r)
	if !ok {
		return
	}
	sort := store.ChannelVideoSort(r.URL.Query().Get("sort"))
	if sort == "" {
		sort = store.SortLatest
	}
	if sort != store.SortLatest && sort != store.SortEasiest {
		writeErr(w, http.StatusBadRequest, "bad_sort", "sort must be latest or easiest")
		return
	}
	var afterTS time.Time
	var afterLevel float64
	afterID := ""
	if c := clip(r.URL.Query().Get("cursor"), 100); c != "" {
		key, vid, found := cutLast(c, "~")
		var err error
		if found && reVideoID.MatchString(vid) {
			if sort == store.SortLatest {
				afterTS, err = time.Parse(time.RFC3339Nano, key)
			} else {
				afterLevel, err = strconv.ParseFloat(key, 32)
			}
		}
		if !found || !reVideoID.MatchString(vid) || err != nil {
			writeErr(w, http.StatusBadRequest, "bad_cursor", "invalid cursor")
			return
		}
		afterID = vid
	}
	cards, err := s.Store.ChannelVideos(r.Context(), caller(r).ID, id, sort, afterTS, float32(afterLevel), afterID, pageSize+1)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	out := map[string]any{"items": cards}
	if len(cards) > pageSize {
		cards = cards[:pageSize]
		last := cards[len(cards)-1]
		key := last.PublishedAt.UTC().Format(time.RFC3339Nano)
		if sort == store.SortEasiest {
			key = strconv.FormatFloat(float64(last.Level), 'g', -1, 32)
		}
		out["items"], out["next_cursor"] = cards, key+"~"+last.ID
	}
	writeJSON(w, http.StatusOK, out)
}

func cutLast(s, sep string) (before, after string, found bool) {
	for i := len(s) - len(sep); i >= 0; i-- {
		if s[i:i+len(sep)] == sep {
			return s[:i], s[i+len(sep):], true
		}
	}
	return s, "", false
}

// getFollowing: GET /v1/me/following — the channels the caller follows, with mute state.
func (s *Server) getFollowing(w http.ResponseWriter, r *http.Request) {
	chs, err := s.Store.FollowedChannels(r.Context(), caller(r).ID)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"items": chs})
}

// mute / unmute: PUT|DELETE /v1/channels/{id}/mute — push alerts only; the channel stays
// followed and its videos still reach the inbox and the Following feed.
func (s *Server) setMute(muted bool) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id, ok := channelParam(w, r)
		if !ok {
			return
		}
		err := s.Store.SetChannelMuted(r.Context(), caller(r).ID, id, muted)
		if errors.Is(err, store.ErrNotFound) {
			writeErr(w, http.StatusNotFound, "not_following", "follow the channel first")
			return
		}
		if err != nil {
			s.internal(w, r, err)
			return
		}
		w.WriteHeader(http.StatusNoContent)
	}
}

// ---------------------------------------------------------------- push tokens & settings

func validOffset(m int16) bool { return m >= -720 && m <= 840 }

// putPushToken: PUT /v1/me/push-token {token, platform, utc_offset_min}. One token per
// app install (X-Device-Id); the app calls it on start and whenever FCM rotates the token.
func (s *Server) putPushToken(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Token        string `json:"token"`
		Platform     string `json:"platform"`
		UTCOffsetMin *int16 `json:"utc_offset_min"`
	}
	if !decode(w, r, 8<<10, &b) {
		return
	}
	c := caller(r)
	if c.DeviceID == "" {
		writeErr(w, http.StatusBadRequest, "device_id_required", "X-Device-Id header required")
		return
	}
	if len(b.Token) < 20 || len(b.Token) > 4096 {
		writeErr(w, http.StatusBadRequest, "bad_token", "invalid push token")
		return
	}
	if b.UTCOffsetMin != nil && !validOffset(*b.UTCOffsetMin) {
		writeErr(w, http.StatusBadRequest, "bad_offset", "utc_offset_min out of range")
		return
	}
	platform := clip(b.Platform, 16)
	if platform == "" {
		platform = c.Platform
	}
	if err := s.Store.SetPushToken(r.Context(), c.ID, c.DeviceID, platform, b.Token); err != nil {
		s.internal(w, r, err)
		return
	}
	if b.UTCOffsetMin != nil {
		if _, err := s.Store.UpdateNotificationPrefs(r.Context(), c.ID, store.NotificationPrefsPatch{UTCOffsetMin: b.UTCOffsetMin}); err != nil {
			s.internal(w, r, err)
			return
		}
	}
	w.WriteHeader(http.StatusNoContent)
}

// deletePushToken: DELETE /v1/me/push-token (sign-out, notifications turned off on the device).
func (s *Server) deletePushToken(w http.ResponseWriter, r *http.Request) {
	c := caller(r)
	if c.DeviceID == "" {
		writeErr(w, http.StatusBadRequest, "device_id_required", "X-Device-Id header required")
		return
	}
	if err := s.Store.DeletePushToken(r.Context(), c.ID, c.DeviceID); err != nil {
		s.internal(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func (s *Server) getNotificationSettings(w http.ResponseWriter, r *http.Request) {
	p, err := s.Store.GetNotificationPrefs(r.Context(), caller(r).ID)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, p)
}

// patchNotificationSettings: PATCH /v1/me/notification-settings
// {enabled, active_start_min, active_end_min, utc_offset_min} (all optional).
func (s *Server) patchNotificationSettings(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Enabled        *bool  `json:"enabled"`
		ActiveStartMin *int16 `json:"active_start_min"`
		ActiveEndMin   *int16 `json:"active_end_min"`
		UTCOffsetMin   *int16 `json:"utc_offset_min"`
	}
	if !decode(w, r, 1<<10, &b) {
		return
	}
	for _, m := range []*int16{b.ActiveStartMin, b.ActiveEndMin} {
		if m != nil && (*m < 0 || *m > 1439) {
			writeErr(w, http.StatusBadRequest, "bad_hours", "active hours are minutes 0..1439")
			return
		}
	}
	if b.UTCOffsetMin != nil && !validOffset(*b.UTCOffsetMin) {
		writeErr(w, http.StatusBadRequest, "bad_offset", "utc_offset_min out of range")
		return
	}
	p, err := s.Store.UpdateNotificationPrefs(r.Context(), caller(r).ID, store.NotificationPrefsPatch{
		Enabled: b.Enabled, ActiveStartMin: b.ActiveStartMin, ActiveEndMin: b.ActiveEndMin, UTCOffsetMin: b.UTCOffsetMin,
	})
	if err != nil {
		s.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, p)
}

// ---------------------------------------------------------------- inbox

// getNotifications: GET /v1/notifications?cursor= (cursor = last id of the previous page).
func (s *Server) getNotifications(w http.ResponseWriter, r *http.Request) {
	var before int64
	if c := r.URL.Query().Get("cursor"); c != "" {
		n, err := strconv.ParseInt(clip(c, 20), 10, 64)
		if err != nil || n <= 0 {
			writeErr(w, http.StatusBadRequest, "bad_cursor", "invalid cursor")
			return
		}
		before = n
	}
	c := caller(r)
	items, err := s.Store.Inbox(r.Context(), c.ID, before, pageSize+1)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	unread, err := s.Store.UnreadCount(r.Context(), c.ID)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	out := map[string]any{"items": items, "unread_count": unread}
	if len(items) > pageSize {
		items = items[:pageSize]
		out["items"], out["next_cursor"] = items, strconv.FormatInt(items[len(items)-1].ID, 10)
	}
	writeJSON(w, http.StatusOK, out)
}

func (s *Server) getUnreadCount(w http.ResponseWriter, r *http.Request) {
	n, err := s.Store.UnreadCount(r.Context(), caller(r).ID)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]int{"unread_count": n})
}

// markNotificationsRead: POST /v1/notifications/read {ids: [...]} or {all: true}.
func (s *Server) markNotificationsRead(w http.ResponseWriter, r *http.Request) {
	var b struct {
		IDs []int64 `json:"ids"`
		All bool    `json:"all"`
	}
	if !decode(w, r, 16<<10, &b) {
		return
	}
	if len(b.IDs) > 500 {
		writeErr(w, http.StatusBadRequest, "too_many_ids", "at most 500 ids")
		return
	}
	c := caller(r)
	if _, err := s.Store.MarkRead(r.Context(), c.ID, b.IDs, b.All); err != nil {
		s.internal(w, r, err)
		return
	}
	s.getUnreadCount(w, r)
}

// ---------------------------------------------------------------- WebSub callback

// websubVerify answers the hub's subscription check (GET) by echoing hub.challenge.
func (s *Server) websubVerify(w http.ResponseWriter, r *http.Request) {
	if s.Notify == nil || !s.Notify.WebSubEnabled() {
		http.NotFound(w, r)
		return
	}
	body, status, err := s.Notify.VerifyIntent(r.Context(), r.URL.Query())
	if err != nil {
		s.internal(w, r, err)
		return
	}
	w.Header().Set("Content-Type", "text/plain; charset=utf-8")
	w.WriteHeader(status)
	_, _ = io.WriteString(w, body)
}

// websubPush receives a hub notification (Atom XML signed with the channel's secret).
func (s *Server) websubPush(w http.ResponseWriter, r *http.Request) {
	if s.Notify == nil || !s.Notify.WebSubEnabled() {
		http.NotFound(w, r)
		return
	}
	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 1<<20))
	if err != nil {
		writeErr(w, http.StatusRequestEntityTooLarge, "too_large", "body too large")
		return
	}
	n, err := s.Notify.HandlePush(r.Context(), r.URL.Query(), r.Header.Get("X-Hub-Signature"), body)
	switch {
	case errors.Is(err, notify.ErrBadSignature):
		// WebSub: acknowledge but ignore, so a forger cannot probe the secret.
		s.Log.Warn("websub push with bad signature", "ip", clientIP(r))
	case errors.Is(err, notify.ErrBadFeed):
		s.Log.Warn("websub push with unreadable body", "err", err)
	case err != nil:
		// Parse or queue error: 5xx makes the hub retry later.
		s.internal(w, r, err)
		return
	case n > 0:
		s.Log.Info("websub new uploads", "channel", r.URL.Query().Get("channel_id"), "videos", n)
	}
	w.WriteHeader(http.StatusNoContent)
}
