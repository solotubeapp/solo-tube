package httpapi

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strconv"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/ratelimit"
	"github.com/solotubeapp/solo-tube/backend/internal/segment"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// Subtitles (final review #34). The translated tracks are the paid-for asset, so:
//
//   - The whole track needs the app's sign-in (a Firebase ID token; guests have one
//     too, so the player works for them unchanged). It is served private (never stored
//     by a shared cache or CDN).
//   - Without a token the endpoint answers a short preview (the first subtitlePreviewSec
//     seconds, at most subtitlePreviewCues cues, "preview": true): what the web site's
//     video pages show, CDN-cacheable.
//   - Limits: per IP for previews; per account a burst limit and a cap on how many
//     different videos' subtitles it reads a day (Config.SubtitleVideosPerUserDay), and
//     the same per IP over all accounts (SubtitleVideosPerIPDay), so creating guest
//     accounts does not get around it. Re-reading a video already read today is free.
const (
	subtitlePreviewSec  = 90
	subtitlePreviewCues = 40

	subtitleAnonPerMinute = 60  // previews per IP
	subtitleUserPerMinute = 120 // full tracks per account (dictation loads several at once)
	subtitleDayWindow     = 25 * time.Hour
)

// SubtitleCue is one bilingual cue as sent to clients.
type SubtitleCue struct {
	ID    int     `json:"i"`
	Start float64 `json:"s"`
	End   float64 `json:"e"`
	EN    string  `json:"en"`
	TR    string  `json:"tr,omitempty"`
}

type subtitleDoc struct {
	VideoID  string        `json:"video_id"`
	Lang     string        `json:"lang"`
	Revision string        `json:"revision"`
	Preview  bool          `json:"preview,omitempty"`
	Cues     []SubtitleCue `json:"cues"`
}

// optionalAuth authenticates requests that carry a bearer token (a bad token is still
// a 401, so the app refreshes it) and lets requests without one through anonymously.
func (s *Server) optionalAuth(next http.Handler) http.Handler {
	authed := s.authenticate(next)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if bearer(r) == "" {
			next.ServeHTTP(w, r)
			return
		}
		authed.ServeHTTP(w, r)
	})
}

// optionalCaller is the signed-in caller, if the request had a token.
func optionalCaller(r *http.Request) (Caller, bool) {
	c, ok := r.Context().Value(ctxUser).(Caller)
	return c, ok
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
	c, signedIn := optionalCaller(r)
	if !s.allowSubtitles(w, r, c, signedIn, id) {
		return
	}
	w.Header().Add("Vary", "Authorization")
	if !signedIn {
		b, err := s.subtitlePreview(r.Context(), id, lang)
		if s.subtitleErr(w, r, err) {
			return
		}
		s.writeCachedJSON(w, r, b)
		return
	}
	b, err := s.subtitleTrack(r.Context(), id, lang)
	if s.subtitleErr(w, r, err) {
		return
	}
	s.writePrivateJSON(w, r, b)
}

func (s *Server) subtitleErr(w http.ResponseWriter, r *http.Request, err error) bool {
	switch {
	case err == nil:
		return false
	case errors.Is(err, store.ErrNotFound):
		writeErr(w, http.StatusNotFound, "not_found", "subtitles not available")
	default:
		s.internal(w, r, err)
	}
	return true
}

// allowSubtitles applies the limits above. Like the other limiters it fails open when
// Redis is unavailable.
func (s *Server) allowSubtitles(w http.ResponseWriter, r *http.Request, c Caller, signedIn bool, videoID string) bool {
	ctx := r.Context()
	now := time.Now()
	tooMany := func(retry time.Duration, msg string) bool {
		w.Header().Set("Retry-After", itoa64(int64(retry.Seconds())))
		writeErr(w, http.StatusTooManyRequests, "rate_limited", msg)
		return false
	}
	ip := clientIP(r)
	if !signedIn {
		key := "rl:subs_anon:" + ip + ":" + itoa64(now.Unix()/60)
		if n, err := ratelimit.Incr(ctx, s.Redis, key, time.Minute+time.Second); err == nil && n > subtitleAnonPerMinute {
			return tooMany(time.Minute, "too many requests")
		}
		return true
	}
	key := "rl:subs_u:" + c.ID.String() + ":" + itoa64(now.Unix()/60)
	if n, err := ratelimit.Incr(ctx, s.Redis, key, time.Minute+time.Second); err == nil && n > subtitleUserPerMinute {
		return tooMany(time.Minute, "too many requests")
	}
	day := now.UTC().Format("20060102")
	untilTomorrow := now.UTC().Truncate(24 * time.Hour).Add(24 * time.Hour).Sub(now)
	perUser, perIP := int64(s.Cfg.SubtitleVideosPerUserDay), int64(s.Cfg.SubtitleVideosPerIPDay)
	if perUser <= 0 {
		perUser = 300
	}
	if perIP <= 0 {
		perIP = 3000
	}
	if ok, err := ratelimit.Distinct(ctx, s.Redis, "subs:d:u:"+c.ID.String()+":"+day, videoID, perUser, subtitleDayWindow); err == nil && !ok {
		return tooMany(untilTomorrow, "daily subtitle limit reached, try again tomorrow")
	}
	if ok, err := ratelimit.Distinct(ctx, s.Redis, "subs:d:ip:"+ip+":"+day, videoID, perIP, subtitleDayWindow); err == nil && !ok {
		return tooMany(untilTomorrow, "daily subtitle limit reached, try again tomorrow")
	}
	return true
}

// subtitleTrack returns the whole bilingual track as JSON (cached in Redis for 10 min).
func (s *Server) subtitleTrack(ctx context.Context, id, lang string) ([]byte, error) {
	cacheKey := "subs:" + id + ":" + lang
	if b, err := s.Redis.Get(ctx, cacheKey).Bytes(); err == nil {
		return b, nil
	}
	en, err := s.Store.GetTrack(ctx, id, "en")
	if err != nil {
		return nil, err
	}
	if en.Status != "published" {
		return nil, store.ErrNotFound
	}
	var cues []segment.Cue
	if err := json.Unmarshal(en.Cues, &cues); err != nil {
		return nil, err
	}
	tr := map[int]string{}
	rev := strconv.Itoa(en.Revision)
	if lang != "en" {
		t, err := s.Store.GetTrack(ctx, id, lang)
		if err != nil && !errors.Is(err, store.ErrNotFound) {
			return nil, err
		}
		if err == nil && t.Status == "published" {
			var lines []struct {
				ID   int    `json:"i"`
				Text string `json:"t"`
			}
			if err := json.Unmarshal(t.Cues, &lines); err != nil {
				return nil, err
			}
			for _, l := range lines {
				tr[l.ID] = l.Text
			}
			rev += "." + strconv.Itoa(t.Revision)
		}
	}
	doc := subtitleDoc{VideoID: id, Lang: lang, Revision: rev, Cues: make([]SubtitleCue, len(cues))}
	for i, c := range cues {
		doc.Cues[i] = SubtitleCue{ID: c.ID, Start: c.Start, End: c.End, EN: c.Text, TR: tr[c.ID]}
	}
	b, _ := json.Marshal(doc) // strings and finite numbers read from JSON: cannot fail
	_ = s.Redis.Set(ctx, cacheKey, b, 10*time.Minute).Err()
	return b, nil
}

// subtitlePreview is the start of the track for callers without a token.
func (s *Server) subtitlePreview(ctx context.Context, id, lang string) ([]byte, error) {
	cacheKey := "subs:p:" + id + ":" + lang
	if b, err := s.Redis.Get(ctx, cacheKey).Bytes(); err == nil {
		return b, nil
	}
	full, err := s.subtitleTrack(ctx, id, lang)
	if err != nil {
		return nil, err
	}
	var doc subtitleDoc
	if err := json.Unmarshal(full, &doc); err != nil {
		return nil, err
	}
	n := 0
	for n < len(doc.Cues) && n < subtitlePreviewCues && doc.Cues[n].Start < subtitlePreviewSec {
		n++
	}
	doc.Cues, doc.Preview = doc.Cues[:n], true
	b, _ := json.Marshal(doc) // strings and finite numbers read from JSON: cannot fail
	_ = s.Redis.Set(ctx, cacheKey, b, 10*time.Minute).Err()
	return b, nil
}

// writePrivateJSON serves a response only the caller's own client may cache (with an
// ETag, so the app revalidates cheaply).
func (s *Server) writePrivateJSON(w http.ResponseWriter, r *http.Request, b []byte) {
	etag := fmt.Sprintf(`"%x"`, fnv64(b))
	w.Header().Set("ETag", etag)
	w.Header().Set("Cache-Control", fmt.Sprintf("private, max-age=%d", int(s.Cfg.PublicCacheMaxAge.Seconds())))
	if r.Header.Get("If-None-Match") == etag {
		w.WriteHeader(http.StatusNotModified)
		return
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	_, _ = w.Write(b)
}
