package httpapi

import (
	"context"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"regexp"
	"strconv"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/google/uuid"

	"github.com/solotubeapp/solo-tube/backend/internal/auth"
	"github.com/solotubeapp/solo-tube/backend/internal/dict"
	"github.com/solotubeapp/solo-tube/backend/internal/feed"
	"github.com/solotubeapp/solo-tube/backend/internal/segment"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/stt"
)

var (
	reVideoID   = regexp.MustCompile(`^[A-Za-z0-9_-]{11}$`)
	reChannelID = regexp.MustCompile(`^UC[A-Za-z0-9_-]{22}$`)
	reEventType = regexp.MustCompile(`^[a-z][a-z0-9_]{1,47}$`)
	// Native languages that can be picked today (others show "Coming soon" in the app).
	activeNativeLangs = map[string]bool{"vi": true}
)

const pageSize = 20

func itoa64(n int64) string { return strconv.FormatInt(n, 10) }

func constantTimeEq(a, b string) bool { return subtle.ConstantTimeCompare([]byte(a), []byte(b)) == 1 }

func videoParam(w http.ResponseWriter, r *http.Request) (string, bool) {
	id := chi.URLParam(r, "id")
	if !reVideoID.MatchString(id) {
		writeErr(w, http.StatusBadRequest, "bad_video_id", "invalid video id")
		return "", false
	}
	return id, true
}

// ---------------------------------------------------------------- catalog

func (s *Server) listTopics(w http.ResponseWriter, r *http.Request) {
	t, err := s.Store.Topics(r.Context())
	if err != nil {
		s.internal(w, r, err)
		return
	}
	w.Header().Set("Cache-Control", "public, max-age=3600")
	writeJSON(w, http.StatusOK, map[string]any{"topics": t})
}

// SubtitleCue is one bilingual cue as sent to clients.
type SubtitleCue struct {
	ID    int     `json:"i"`
	Start float64 `json:"s"`
	End   float64 `json:"e"`
	EN    string  `json:"en"`
	TR    string  `json:"tr,omitempty"`
}

func (s *Server) getSubtitles(w http.ResponseWriter, r *http.Request) {
	id, ok := videoParam(w, r)
	if !ok {
		return
	}
	lang := r.URL.Query().Get("lang")
	if lang == "" {
		lang = "vi"
	}
	if !activeNativeLangs[lang] && lang != "en" {
		writeErr(w, http.StatusBadRequest, "bad_lang", "unsupported language")
		return
	}
	cacheKey := "subs:" + id + ":" + lang
	if b, err := s.Redis.Get(r.Context(), cacheKey).Bytes(); err == nil {
		s.writeCachedJSON(w, r, b)
		return
	}
	en, err := s.Store.GetTrack(r.Context(), id, "en")
	if errors.Is(err, store.ErrNotFound) || (err == nil && en.Status != "published") {
		writeErr(w, http.StatusNotFound, "not_found", "subtitles not available")
		return
	}
	if err != nil {
		s.internal(w, r, err)
		return
	}
	var cues []segment.Cue
	if err := json.Unmarshal(en.Cues, &cues); err != nil {
		s.internal(w, r, err)
		return
	}
	tr := map[int]string{}
	rev := strconv.Itoa(en.Revision)
	if lang != "en" {
		t, err := s.Store.GetTrack(r.Context(), id, lang)
		if err != nil && !errors.Is(err, store.ErrNotFound) {
			s.internal(w, r, err)
			return
		}
		if err == nil && t.Status == "published" {
			var lines []struct {
				ID   int    `json:"i"`
				Text string `json:"t"`
			}
			if err := json.Unmarshal(t.Cues, &lines); err != nil {
				s.internal(w, r, err)
				return
			}
			for _, l := range lines {
				tr[l.ID] = l.Text
			}
			rev += "." + strconv.Itoa(t.Revision)
		}
	}
	out := make([]SubtitleCue, len(cues))
	for i, c := range cues {
		out[i] = SubtitleCue{ID: c.ID, Start: c.Start, End: c.End, EN: c.Text, TR: tr[c.ID]}
	}
	b, err := json.Marshal(map[string]any{"video_id": id, "lang": lang, "revision": rev, "cues": out})
	if err != nil {
		s.internal(w, r, err)
		return
	}
	_ = s.Redis.Set(r.Context(), cacheKey, b, 10*time.Minute).Err()
	s.writeCachedJSON(w, r, b)
}

// writeCachedJSON serves public JSON with an ETag so the CDN and the app can revalidate cheaply.
func (s *Server) writeCachedJSON(w http.ResponseWriter, r *http.Request, b []byte) {
	etag := fmt.Sprintf(`"%x"`, fnv64(b))
	w.Header().Set("ETag", etag)
	w.Header().Set("Cache-Control", fmt.Sprintf("public, max-age=%d, stale-while-revalidate=86400", int(s.Cfg.PublicCacheMaxAge.Seconds())))
	if r.Header.Get("If-None-Match") == etag {
		w.WriteHeader(http.StatusNotModified)
		return
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	_, _ = w.Write(b)
}

func fnv64(b []byte) uint64 {
	h := uint64(14695981039346656037)
	for _, c := range b {
		h ^= uint64(c)
		h *= 1099511628211
	}
	return h
}

// ---------------------------------------------------------------- me

func (s *Server) getMe(w http.ResponseWriter, r *http.Request) {
	u, err := s.Store.GetUser(r.Context(), caller(r).ID)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	// Wave 3: the plan as it applies on this device (Premium, device slot, limits).
	e, err := s.entitlementOf(r)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, struct {
		store.User
		Entitlement entitlement `json:"entitlement"`
	}{u, e})
}

type patchMeBody struct {
	NativeLang  *string  `json:"native_lang"`
	Level       *float32 `json:"level"`
	Topics      []int16  `json:"topics"`
	DisplayName *string  `json:"display_name"`
	Onboarded   bool     `json:"onboarded"`
}

func (s *Server) patchMe(w http.ResponseWriter, r *http.Request) {
	var b patchMeBody
	if !decode(w, r, 4<<10, &b) {
		return
	}
	if b.NativeLang != nil && !activeNativeLangs[*b.NativeLang] {
		writeErr(w, http.StatusBadRequest, "bad_lang", "native language not available yet")
		return
	}
	if b.Level != nil && (*b.Level < 1 || *b.Level > 10) {
		writeErr(w, http.StatusBadRequest, "bad_level", "level must be between 1 and 10")
		return
	}
	if b.Topics != nil {
		seen := map[int16]bool{}
		for _, t := range b.Topics {
			if t < 1 || t > 10 || seen[t] {
				writeErr(w, http.StatusBadRequest, "bad_topics", "unknown or duplicate topic")
				return
			}
			seen[t] = true
		}
		if len(b.Topics) < 3 {
			writeErr(w, http.StatusBadRequest, "bad_topics", "pick at least 3 topics")
			return
		}
	}
	if b.DisplayName != nil && len(*b.DisplayName) > 60 {
		writeErr(w, http.StatusBadRequest, "bad_name", "name too long")
		return
	}
	c := caller(r)
	if err := s.Store.UpdateProfile(r.Context(), c.ID, store.ProfileUpdate{
		NativeLang: b.NativeLang, Level: b.Level, Topics: b.Topics, DisplayName: b.DisplayName, Onboarded: b.Onboarded,
	}); err != nil {
		s.internal(w, r, err)
		return
	}
	s.getMe(w, r)
}

func (s *Server) deleteMe(w http.ResponseWriter, r *http.Request) {
	c := caller(r)
	if err := s.Store.DeleteUser(r.Context(), c.ID); err != nil {
		s.internal(w, r, err)
		return
	}
	s.users.drop(c.ID)
	w.WriteHeader(http.StatusNoContent)
}

// mergeGuest moves a guest session's history into the signed-in account. The app calls it
// when sign-in landed on an existing account instead of linking the guest user.
func (s *Server) mergeGuest(w http.ResponseWriter, r *http.Request) {
	var b struct {
		GuestToken string `json:"guest_token"`
	}
	if !decode(w, r, 8<<10, &b) {
		return
	}
	c := caller(r)
	if c.Identity.Anonymous {
		writeErr(w, http.StatusBadRequest, "not_signed_in", "sign in before merging a guest session")
		return
	}
	gid, err := s.Verifier.Verify(r.Context(), b.GuestToken)
	if err != nil || !gid.Anonymous {
		writeErr(w, http.StatusBadRequest, "bad_guest_token", "guest token invalid or not anonymous")
		return
	}
	from, err := s.Store.UserIDByFirebaseUID(r.Context(), gid.FirebaseUID)
	if errors.Is(err, store.ErrNotFound) {
		w.WriteHeader(http.StatusNoContent)
		return
	}
	if err != nil {
		s.internal(w, r, err)
		return
	}
	if err := s.Store.MergeUsers(r.Context(), from, c.ID); err != nil {
		s.internal(w, r, err)
		return
	}
	s.users.drop(from)
	w.WriteHeader(http.StatusNoContent)
}

func (s *Server) getSettings(w http.ResponseWriter, r *http.Request) {
	raw, err := s.Store.GetSettings(r.Context(), caller(r).ID)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	_, _ = w.Write(raw)
}

// settingKeys whitelists the settings document so clients cannot store arbitrary blobs.
var settingKeys = map[string]bool{
	"sub_en": true, "sub_native": true, "rate": true, "auto_pause": true, "loop": true, "sub_size": true,
	"blur_en": true, "theme_mode": true, "accent": true, "haptics": true, "seasonal_effects": true,
	"flashcard_front": true, // wave 2: "en" or "native"
}

func (s *Server) patchSettings(w http.ResponseWriter, r *http.Request) {
	var patch map[string]json.RawMessage
	r.Body = http.MaxBytesReader(w, r.Body, 4<<10)
	if err := json.NewDecoder(r.Body).Decode(&patch); err != nil {
		writeErr(w, http.StatusBadRequest, "bad_request", "invalid JSON body")
		return
	}
	for k, v := range patch {
		if !settingKeys[k] || len(v) > 64 {
			writeErr(w, http.StatusBadRequest, "bad_setting", "unknown setting "+clip(k, 40))
			return
		}
	}
	b, _ := json.Marshal(patch)
	out, err := s.Store.MergeSettings(r.Context(), caller(r).ID, b)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	_, _ = w.Write(out)
}

// ---------------------------------------------------------------- feed & videos

func (s *Server) userLevel(r *http.Request) (store.User, error) {
	return s.Store.GetUser(r.Context(), caller(r).ID)
}

func (s *Server) getFeed(w http.ResponseWriter, r *http.Request) {
	c := caller(r)
	cursor := clip(r.URL.Query().Get("cursor"), 200)
	u, err := s.userLevel(r)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	var page any
	switch chi.URLParam(r, "tab") {
	case "for_you":
		page, err = s.Feed.ForYou(r.Context(), c.ID, u.Level, cursor, pageSize)
	case "following":
		page, err = s.Feed.Following(r.Context(), c.ID, cursor, pageSize)
	case "trending":
		page, err = s.Feed.Trending(r.Context(), c.ID, u.Level, cursor, pageSize)
	default:
		writeErr(w, http.StatusNotFound, "unknown_tab", "unknown feed tab")
		return
	}
	if err != nil {
		if errors.Is(err, feed.ErrBadCursor) {
			writeErr(w, http.StatusBadRequest, "bad_cursor", "invalid cursor")
			return
		}
		s.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, page)
}

func (s *Server) getContinue(w http.ResponseWriter, r *http.Request) {
	card, err := s.Store.ContinueWatching(r.Context(), caller(r).ID)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"item": card})
}

func (s *Server) getVideo(w http.ResponseWriter, r *http.Request) {
	id, ok := videoParam(w, r)
	if !ok {
		return
	}
	d, err := s.Store.GetVideoDetail(r.Context(), caller(r).ID, id)
	if errors.Is(err, store.ErrNotFound) {
		writeErr(w, http.StatusNotFound, "not_found", "video not available")
		return
	}
	if err != nil {
		s.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, d)
}

func (s *Server) getRelated(w http.ResponseWriter, r *http.Request) {
	id, ok := videoParam(w, r)
	if !ok {
		return
	}
	c := caller(r)
	u, err := s.userLevel(r)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	idsList, err := s.Store.RelatedIDs(r.Context(), c.ID, id, u.Level, 10)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	cards, err := s.Store.CardsByIDs(r.Context(), c.ID, idsList)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"items": cards})
}

func (s *Server) putProgress(w http.ResponseWriter, r *http.Request) {
	id, ok := videoParam(w, r)
	if !ok {
		return
	}
	var b struct {
		PositionSec  float32 `json:"position_sec"`
		WatchedDelta float32 `json:"watched_delta_sec"`
		DurationSec  float32 `json:"duration_sec"`
		Completed    bool    `json:"completed"`
		// Profile (wave 2): the learner's UTC offset in minutes, so the watched delta
		// lands on their local day (Minutes watched chart). Older apps omit it.
		TZOffset *int `json:"tz_offset"`
	}
	if !decode(w, r, 1<<10, &b) {
		return
	}
	if b.PositionSec < 0 || b.PositionSec > 6*3600 || b.WatchedDelta < 0 || b.WatchedDelta > 600 {
		writeErr(w, http.StatusBadRequest, "bad_progress", "position or delta out of range")
		return
	}
	var watchDay time.Time
	if b.TZOffset != nil && b.WatchedDelta > 0 {
		day, ok := learnerToday(w, strconv.Itoa(*b.TZOffset), time.Now())
		if !ok {
			return
		}
		watchDay = day
	}
	completed := b.Completed || (b.DurationSec > 0 && b.PositionSec >= 0.9*b.DurationSec)
	c := caller(r)
	if err := s.Store.SaveProgress(r.Context(), c.ID, id, b.PositionSec, b.WatchedDelta, completed); err != nil {
		if store.IsForeignKeyViolation(err) {
			writeErr(w, http.StatusNotFound, "not_found", "unknown video")
			return
		}
		s.internal(w, r, err)
		return
	}
	if !watchDay.IsZero() {
		// The progress is saved: failing now would make the app resend the delta and
		// count it twice in watch_progress, so a lost chart sample is only logged.
		if err := s.Store.AddWatchTime(r.Context(), c.ID, watchDay, b.WatchedDelta); err != nil {
			s.Log.Warn("add watch time", "err", err)
		}
	}
	if completed {
		// A finished video pulls the interest vector toward it (plan: vector sở thích).
		if err := s.Store.UpdateInterest(r.Context(), c.ID, id, 0.15); err != nil && !errors.Is(err, store.ErrNotFound) {
			s.Log.Warn("update interest", "err", err)
		}
	}
	w.WriteHeader(http.StatusNoContent)
}

func (s *Server) postFeedback(w http.ResponseWriter, r *http.Request) {
	id, ok := videoParam(w, r)
	if !ok {
		return
	}
	var b struct {
		Type string `json:"type"`
	}
	if !decode(w, r, 1<<10, &b) {
		return
	}
	c := caller(r)
	switch b.Type {
	case "like", "not_interested", "block_channel", "too_hard", "too_easy":
	default:
		writeErr(w, http.StatusBadRequest, "bad_type", "unknown feedback type")
		return
	}
	if err := s.Store.AddFeedback(r.Context(), c.ID, id, b.Type); err != nil {
		if errors.Is(err, store.ErrNotFound) {
			writeErr(w, http.StatusNotFound, "not_found", "unknown video")
			return
		}
		s.internal(w, r, err)
		return
	}
	// Too hard / too easy adjusts the learner's level right away (max ±0.25 per signal).
	switch b.Type {
	case "too_hard":
		err := s.Store.AdjustLevel(r.Context(), c.ID, -0.25)
		if err != nil {
			s.internal(w, r, err)
			return
		}
	case "too_easy":
		if err := s.Store.AdjustLevel(r.Context(), c.ID, 0.25); err != nil {
			s.internal(w, r, err)
			return
		}
	}
	w.WriteHeader(http.StatusNoContent)
}

func (s *Server) follow(w http.ResponseWriter, r *http.Request) {
	id := chi.URLParam(r, "id")
	if !reChannelID.MatchString(id) {
		writeErr(w, http.StatusBadRequest, "bad_channel_id", "invalid channel id")
		return
	}
	if err := s.Store.Follow(r.Context(), caller(r).ID, id); err != nil {
		if errors.Is(err, store.ErrNotFound) {
			writeErr(w, http.StatusNotFound, "not_found", "unknown channel")
			return
		}
		s.internal(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func (s *Server) unfollow(w http.ResponseWriter, r *http.Request) {
	id := chi.URLParam(r, "id")
	if !reChannelID.MatchString(id) {
		writeErr(w, http.StatusBadRequest, "bad_channel_id", "invalid channel id")
		return
	}
	if err := s.Store.Unfollow(r.Context(), caller(r).ID, id); err != nil {
		s.internal(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// ---------------------------------------------------------------- dictionary

func (s *Server) lookupWord(w http.ResponseWriter, r *http.Request) {
	word := chi.URLParam(r, "word")
	lang := r.URL.Query().Get("lang")
	if lang == "" {
		u, err := s.userLevel(r)
		if err != nil {
			s.internal(w, r, err)
			return
		}
		lang = u.NativeLang
	}
	if !activeNativeLangs[lang] {
		writeErr(w, http.StatusBadRequest, "bad_lang", "unsupported language")
		return
	}
	// Wave 3: every lookup that returns a translation counts toward the Free daily
	// translations (a word already translated today is free again), whatever src says:
	// the client cannot choose a free kind. src=audio (pronunciation) does not count
	// and gets the entry without its translation; it is capped per day so that it
	// cannot be used to fill the dictionary for free. The quota is checked before the
	// dictionary is asked, and a lookup that fails gives the translation back.
	src := r.URL.Query().Get("src")
	if src != "" && src != "tap" && src != "ref" && src != "audio" {
		writeErr(w, http.StatusBadRequest, "bad_src", "src must be tap, ref or audio")
		return
	}
	tzOff, ok := translateOffset(w, r.URL.Query().Get("tz_offset"))
	if !ok {
		return
	}
	var charge translationCharge
	if src == "audio" {
		if !s.allowAudioLookup(r, tzOff) {
			writeErr(w, http.StatusTooManyRequests, "lookup_limit", "too many lookups today, try again tomorrow")
			return
		}
	} else {
		q, ch, allowed, err := s.spendTranslation(r, dict.NormalizeForm(word), tzOff)
		if err != nil {
			s.internal(w, r, err)
			return
		}
		if !allowed {
			w.Header().Set("Cache-Control", "no-store")
			writeJSON(w, http.StatusTooManyRequests, map[string]any{
				"error": map[string]string{"code": "translate_limit", "message": "today's free translations are used up"},
				"quota": q,
			})
			return
		}
		charge = ch
		setTranslationHeaders(w, q)
	}
	e, err := s.Dict.Lookup(r.Context(), word, lang, caller(r).ID.String())
	if err != nil {
		s.refund(r.Context(), caller(r).ID, charge)
		for _, h := range []string{"X-Translations-Used", "X-Translations-Limit", "X-Translations-Bonus"} {
			w.Header().Del(h)
		}
	}
	if src == "audio" {
		e = e.AudioOnly()
	}
	switch {
	case errors.Is(err, dict.ErrBudget):
		writeErr(w, http.StatusTooManyRequests, "lookup_limit", "too many new words today, try again later")
	case errors.Is(err, dict.ErrNotAWord):
		writeErr(w, http.StatusBadRequest, "not_a_word", "not a dictionary word")
	case errors.Is(err, store.ErrNotFound):
		writeErr(w, http.StatusNotFound, "not_found", "no entry for this word")
	case err != nil:
		s.Log.Error("dictionary lookup", "err", err, "word", clip(word, 40))
		writeErr(w, http.StatusServiceUnavailable, "dictionary_unavailable", "dictionary temporarily unavailable")
	default:
		if w.Header().Get("X-Translations-Used") != "" {
			w.Header().Set("Cache-Control", "private, no-store") // the counts change
		} else {
			w.Header().Set("Cache-Control", "private, max-age=86400")
		}
		writeJSON(w, http.StatusOK, e)
	}
}

// audioLookupsPerDay caps a Free learner's pronunciation lookups (src=audio) per
// learner-local day.
const audioLookupsPerDay = 150

func (s *Server) allowAudioLookup(r *http.Request, tzOffset int) bool {
	if p, err := s.premium(r); err != nil || p {
		return true
	}
	uid := caller(r).ID
	day := s.translateDay(r.Context(), uid, tzOffset, time.Now())
	key := "lk:a:" + uid.String() + ":" + day.Format(time.DateOnly)
	n, err := s.Redis.Incr(r.Context(), key).Result()
	if err != nil {
		return true
	}
	if n == 1 {
		s.Redis.Expire(r.Context(), key, 49*time.Hour)
	}
	return n <= audioLookupsPerDay
}

// ---------------------------------------------------------------- events

type eventIn struct {
	EventID     uuid.UUID       `json:"event_id"`
	SessionID   *uuid.UUID      `json:"session_id"`
	Type        string          `json:"type"`
	VideoID     *string         `json:"video_id"`
	ChannelID   *string         `json:"channel_id"`
	RequestID   *uuid.UUID      `json:"request_id"`
	Rank        *int            `json:"rank"`
	Surface     *string         `json:"surface"`
	PositionSec *float32        `json:"position_sec"`
	ClientTS    *time.Time      `json:"client_ts"`
	Props       json.RawMessage `json:"props"`
}

const maxEventsPerBatch = 200

func (s *Server) postEvents(w http.ResponseWriter, r *http.Request) {
	var b struct {
		BatchID uuid.UUID `json:"batch_id"`
		Events  []eventIn `json:"events"`
	}
	if !decode(w, r, 512<<10, &b) {
		return
	}
	if len(b.Events) > maxEventsPerBatch {
		writeErr(w, http.StatusRequestEntityTooLarge, "too_many_events", "at most 200 events per batch")
		return
	}
	c := caller(r)
	uid := c.ID
	evs := make([]store.Event, 0, len(b.Events))
	rejected := 0
	for _, e := range b.Events {
		if e.EventID == uuid.Nil || !reEventType.MatchString(e.Type) || len(e.Props) > 4<<10 ||
			(e.VideoID != nil && !reVideoID.MatchString(*e.VideoID)) ||
			(e.ChannelID != nil && !reChannelID.MatchString(*e.ChannelID)) ||
			(e.Surface != nil && len(*e.Surface) > 32) {
			rejected++
			continue
		}
		if e.ClientTS != nil && (e.ClientTS.After(time.Now().Add(24*time.Hour)) || e.ClientTS.Before(time.Now().Add(-30*24*time.Hour))) {
			e.ClientTS = nil // clock is off; keep the event, drop the bogus time
		}
		evs = append(evs, store.Event{
			EventID: e.EventID, UserID: &uid, SessionID: e.SessionID, EventType: e.Type, VideoID: e.VideoID,
			ChannelID: e.ChannelID, RequestID: e.RequestID, Rank: e.Rank, Surface: e.Surface, PositionSec: e.PositionSec,
			ClientTS: e.ClientTS, Platform: c.Platform, AppVersion: c.Version, Props: e.Props,
		})
	}
	if len(evs) == 0 {
		writeJSON(w, http.StatusOK, map[string]int64{"accepted": 0, "rejected": int64(rejected)})
		return
	}
	// The app resends a failed batch unchanged with the same batch id, so one key per
	// batch (not per event) is enough to drop retries; it keeps Redis small at scale.
	// If Redis is down the batch is accepted (a rare duplicate beats lost data).
	dedupeKey := ""
	if b.BatchID != uuid.Nil {
		dedupeKey = "evb:" + uid.String() + ":" + b.BatchID.String()
		fresh, err := s.Redis.SetNX(r.Context(), dedupeKey, 1, 24*time.Hour).Result()
		if err == nil && !fresh {
			writeJSON(w, http.StatusOK, map[string]int64{"accepted": 0, "rejected": int64(rejected)}) // already stored
			return
		}
	}
	n, err := s.Store.InsertEvents(r.Context(), evs)
	if err != nil {
		if dedupeKey != "" {
			s.Redis.Del(context.WithoutCancel(r.Context()), dedupeKey) // let the app retry the batch
		}
		s.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]int64{"accepted": n, "rejected": int64(rejected)})
}

// ---------------------------------------------------------------- OTP

func (s *Server) otpStart(w http.ResponseWriter, r *http.Request) {
	if s.OTP == nil {
		writeErr(w, http.StatusServiceUnavailable, "email_signin_unavailable", "email sign-in is not available yet")
		return
	}
	var b struct {
		Email string `json:"email"`
	}
	if !decode(w, r, 1<<10, &b) {
		return
	}
	err := s.OTP.Request(r.Context(), b.Email, clientIP(r))
	switch {
	case errors.Is(err, auth.ErrBadEmail):
		writeErr(w, http.StatusBadRequest, "bad_email", "invalid email address")
	case errors.Is(err, auth.ErrRateLimited):
		writeErr(w, http.StatusTooManyRequests, "rate_limited", "too many codes requested, try again later")
	case err != nil:
		s.internal(w, r, err)
	default:
		w.WriteHeader(http.StatusNoContent)
	}
}

func (s *Server) otpVerify(w http.ResponseWriter, r *http.Request) {
	if s.OTP == nil {
		writeErr(w, http.StatusServiceUnavailable, "email_signin_unavailable", "email sign-in is not available yet")
		return
	}
	var b struct {
		Email string `json:"email"`
		Code  string `json:"code"`
	}
	if !decode(w, r, 1<<10, &b) {
		return
	}
	tok, err := s.OTP.Verify(r.Context(), b.Email, b.Code)
	switch {
	case errors.Is(err, auth.ErrBadEmail):
		writeErr(w, http.StatusBadRequest, "bad_email", "invalid email address")
	case errors.Is(err, auth.ErrCodeInvalid):
		writeErr(w, http.StatusUnauthorized, "bad_code", "code is wrong or expired")
	case err != nil:
		s.internal(w, r, err)
	default:
		writeJSON(w, http.StatusOK, map[string]string{"custom_token": tok})
	}
}

// ---------------------------------------------------------------- edge agent

func (s *Server) edgeLease(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Agent string `json:"agent"`
	}
	if !decode(w, r, 1<<10, &b) {
		return
	}
	if b.Agent == "" {
		writeErr(w, http.StatusBadRequest, "bad_agent", "agent name required")
		return
	}
	job, err := s.Store.LeaseAudioJob(r.Context(), clip(b.Agent, 64), 45*time.Minute, 4)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	if job == nil {
		w.WriteHeader(http.StatusNoContent)
		return
	}
	writeJSON(w, http.StatusOK, job)
}

func (s *Server) edgeTranscript(w http.ResponseWriter, r *http.Request) {
	id, ok := videoParam(w, r)
	if !ok {
		return
	}
	var b struct {
		Agent      string         `json:"agent"`
		Transcript stt.Transcript `json:"transcript"`
	}
	r.Body = http.MaxBytesReader(w, r.Body, 64<<20)
	if err := json.NewDecoder(r.Body).Decode(&b); err != nil {
		writeErr(w, http.StatusBadRequest, "bad_request", "invalid transcript body")
		return
	}
	t := b.Transcript
	if len(t.Words) == 0 || len(t.Segments) == 0 {
		writeErr(w, http.StatusBadRequest, "empty_transcript", "transcript has no words")
		return
	}
	if t.Language != "" && t.Language != "en" {
		_ = s.Store.ReleaseLease(r.Context(), id, b.Agent, "audio language "+t.Language, true)
		w.WriteHeader(http.StatusNoContent)
		return
	}
	err := s.Store.SaveTranscript(r.Context(), id, b.Agent, "stt", t.Model, "en", t.Words, t.Segments)
	if errors.Is(err, store.ErrNotFound) {
		writeErr(w, http.StatusConflict, "lease_lost", "this job is no longer leased to you")
		return
	}
	if err != nil {
		s.internal(w, r, err)
		return
	}
	if err := s.Pipeline.EnqueueProcess(r.Context(), id); err != nil {
		s.internal(w, r, err) // the sweep job re-enqueues transcribed videos, so nothing is lost
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func (s *Server) edgeFail(w http.ResponseWriter, r *http.Request) {
	id, ok := videoParam(w, r)
	if !ok {
		return
	}
	var b struct {
		Agent     string `json:"agent"`
		Reason    string `json:"reason"`
		Permanent bool   `json:"permanent"`
	}
	if !decode(w, r, 4<<10, &b) {
		return
	}
	err := s.Store.ReleaseLease(r.Context(), id, b.Agent, clip(b.Reason, 300), b.Permanent)
	if errors.Is(err, store.ErrNotFound) {
		writeErr(w, http.StatusConflict, "lease_lost", "this job is no longer leased to you")
		return
	}
	if err != nil {
		s.internal(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}
