// Package httpapi is the public JSON API used by the mobile app and the web.
package httpapi

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"log/slog"
	"net"
	"net/http"
	"runtime/debug"
	"strings"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/go-chi/chi/v5/middleware"
	"github.com/google/uuid"
	"github.com/redis/go-redis/v9"
	"golang.org/x/sync/singleflight"

	"github.com/solotubeapp/solo-tube/backend/internal/auth"
	"github.com/solotubeapp/solo-tube/backend/internal/config"
	"github.com/solotubeapp/solo-tube/backend/internal/dict"
	"github.com/solotubeapp/solo-tube/backend/internal/explain"
	"github.com/solotubeapp/solo-tube/backend/internal/feed"
	"github.com/solotubeapp/solo-tube/backend/internal/notify"
	"github.com/solotubeapp/solo-tube/backend/internal/pipeline"
	"github.com/solotubeapp/solo-tube/backend/internal/ratelimit"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// Server holds the API dependencies.
type Server struct {
	Cfg      config.Config
	Store    *store.Store
	Redis    *redis.Client
	Verifier auth.Verifier
	OTP      *auth.OTP // nil when email sign-in is not configured
	Feed     *feed.Service
	Dict     *dict.Service
	Pipeline *pipeline.Pipeline // used by the edge endpoints to enqueue processing
	Explain  *explain.Service   // AI explain (wave 2); nil = unavailable
	Notify   *notify.Service    // WebSub callback (nil: endpoint off)
	IAP      IAP                // In-App Purchase stores (wave 3); zero value: purchases off
	Log      *slog.Logger
	// Vetter resolves and checks channels suggested in the channel vote (wave 3);
	// nil (no YouTube API key) = suggestions wait for an admin's review.
	Vetter ChannelVetter
	// Account deletion (account.go). Accounts deletes the Firebase Auth user (nil: no
	// service-account credentials, only our data is deleted); AppleRevoke revokes Sign
	// in with Apple tokens (nil: no Sign in with Apple key configured).
	Accounts    AccountDeleter
	AppleRevoke AppleRevoker

	users        userCache
	userLoads    singleflight.Group // one user lookup per identity at a time
	deviceSeen   userCache          // user|device|key whose last use was recorded recently
	deviceBadKey userCache          // user|device|key refused recently (bound to another install key)
	theme        themeCache         // rendered GET /v1/config/theme (wave 3)
}

// Router builds the HTTP handler.
func (s *Server) Router() http.Handler {
	r := chi.NewRouter()
	r.Use(middleware.RequestID, s.realIP, s.recoverer, s.logRequests, s.cors)
	r.Use(middleware.Timeout(30 * time.Second))

	r.Get("/healthz", func(w http.ResponseWriter, _ *http.Request) {
		writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
	})
	r.Get("/readyz", s.ready)

	r.Route("/v1", func(r chi.Router) {
		// Public, CDN-cacheable reads (no user data in the response).
		r.Group(func(r chi.Router) {
			r.Use(s.rateLimitIP("pub", 600, time.Minute))
			r.Get("/topics", s.listTopics)
			// Share links (wave 3): what a /s/<id> link opens (counts an open).
			r.Get("/links/{id}", s.getLink)
			// Seasonal themes (wave 3, seasonal.go).
			r.Get("/config/theme", s.getThemeConfig)
			r.Get("/config/theme/{pack}/playlist", s.getThemePlaylist)
			// Public catalog for the web site's SEO pages and sitemap (wave 4, seo.go).
			r.Get("/public/videos/{id}", s.getPublicVideo)
			r.Get("/public/channels/{id}", s.getPublicChannel)
			r.Get("/public/topics/{slug}", s.getPublicTopic)
			r.Get("/public/sitemap", s.getPublicSitemap)
		})
		// Subtitles (subtitles.go): the whole track with the app's token (guests too),
		// a short public preview without one; per-account and per-IP daily caps.
		r.Group(func(r chi.Router) {
			r.Use(s.rateLimitIP("subs", 600, time.Minute), s.optionalAuth)
			r.Get("/videos/{id}/subtitles", s.getSubtitles)
		})
		// Landing site "Notify me at launch" (waitlist.go): no account, 20 a day per IP.
		r.With(s.rateLimitIP("waitlist", 20, 24*time.Hour)).Post("/public/launch-notify", s.launchNotify)
		// Email one-time code (no Firebase token yet).
		r.Group(func(r chi.Router) {
			r.Use(s.rateLimitIP("otp", 20, time.Hour))
			r.Post("/auth/email/start", s.otpStart)
			r.Post("/auth/email/verify", s.otpVerify)
		})
		// Everything else needs a Firebase ID token (anonymous users included).
		r.Group(func(r chi.Router) {
			r.Use(s.authenticate, s.rateLimitUser("api", 600, time.Minute))
			r.Get("/me", s.getMe)
			r.Patch("/me", s.patchMe)
			r.Delete("/me", s.deleteMe)
			r.Post("/me/merge", s.mergeGuest)
			r.Get("/me/settings", s.getSettings)
			r.Patch("/me/settings", s.patchSettings)
			r.Get("/feed/{tab}", s.getFeed)
			r.Get("/continue", s.getContinue)
			r.Get("/videos/{id}", s.getVideo)
			r.Get("/videos/{id}/related", s.getRelated)
			r.Put("/videos/{id}/progress", s.putProgress)
			r.Post("/videos/{id}/feedback", s.postFeedback)
			r.Put("/channels/{id}/follow", s.follow)
			r.Delete("/channels/{id}/follow", s.unfollow)
			r.With(s.rateLimitUser("dict", 120, time.Minute)).Get("/dictionary/{word}", s.lookupWord)
			r.With(s.rateLimitUser("events", 120, time.Minute)).Post("/events", s.postEvents)
			// Wave 2: saved words, flashcards, streak (words.go).
			r.Get("/words", s.getWords)
			r.Group(func(r chi.Router) {
				r.Use(s.rateLimitUser("words", 240, time.Minute))
				r.Put("/words/{lemma}", s.putWord)
				r.Delete("/words/{lemma}", s.deleteWord)
				r.Post("/words/reviews", s.postReviews)
				r.Post("/streak/activity", s.postActivity)
			})
			r.Get("/streak", s.getStreak)
			// AI explain + dictation (wave 2).
			r.Get("/explain/quota", s.getExplainQuota)
			r.Group(func(r chi.Router) {
				r.Use(s.rateLimitUser("explain", 20, time.Minute), s.rateLimitUser("explain_h", 120, time.Hour))
				r.Post("/explain", s.postExplain)
				r.Post("/explain/{id}/followup", s.postExplainFollowup)
			})
			r.Get("/dictation/today", s.getDictationToday)
			r.With(s.rateLimitUser("dictation", 60, time.Minute)).Post("/dictation/done", s.postDictationDone)
			r.Get("/dictation/sources", s.getDictationSources)
			// Clips (wave 2).
			r.Get("/clips/feed/{tab}", s.getClipFeed)
			r.Get("/clips/saved", s.getSavedClips)
			r.Get("/videos/{id}/clips", s.getVideoClips)
			r.With(s.rateLimitUser("clipsave", 120, time.Minute)).Put("/clips/{id}/save", s.putSavedClip)
			r.With(s.rateLimitUser("clipsave", 120, time.Minute)).Delete("/clips/{id}/save", s.deleteSavedClip)

			// Search + new-video notifications (wave 2).
			r.With(s.rateLimitUser("search", 60, time.Minute)).Get("/search", s.search)
			r.With(s.rateLimitUser("suggest", 240, time.Minute)).Get("/search/suggest", s.searchSuggest)
			r.Get("/channels/{id}", s.getChannel)
			r.Get("/channels/{id}/videos", s.getChannelVideos)
			r.Put("/channels/{id}/mute", s.setMute(true))
			r.Delete("/channels/{id}/mute", s.setMute(false))
			r.Get("/me/following", s.getFollowing)
			r.With(s.rateLimitUser("push_token", 30, time.Hour)).Put("/me/push-token", s.putPushToken)
			r.Delete("/me/push-token", s.deletePushToken)
			r.Get("/me/notification-settings", s.getNotificationSettings)
			r.Patch("/me/notification-settings", s.patchNotificationSettings)
			r.Get("/notifications", s.getNotifications)
			r.Get("/notifications/unread-count", s.getUnreadCount)
			r.Post("/notifications/read", s.markNotificationsRead)

			// Profile & Channel pages (wave 2, profile.go).
			r.Get("/me/saved-videos", s.getSavedVideos)
			r.With(s.rateLimitUser("videosave", 120, time.Minute)).Put("/videos/{id}/save", s.putSavedVideo)
			r.With(s.rateLimitUser("videosave", 120, time.Minute)).Delete("/videos/{id}/save", s.deleteSavedVideo)
			r.Get("/me/history", s.getWatchHistory)
			r.Get("/me/watch-time", s.getWatchTime)
			r.Get("/channels/{id}/clips", s.getChannelClips)
			r.Get("/channels/{id}/words", s.getChannelWords)

			// Premium, In-App Purchase, Free limits, devices (wave 3: premium.go, iap.go, translate.go).
			r.Get("/me/entitlement", s.getEntitlement)
			r.Get("/translations/quota", s.getTranslationQuota)
			r.Get("/me/stats", s.getStats)
			r.Get("/me/devices", s.getDevices)
			r.Group(func(r chi.Router) {
				r.Use(s.rateLimitUser("devices", 20, time.Hour))
				r.Post("/me/devices/claim", s.claimDevice)
				r.Delete("/me/devices/{id}", s.removeDevice)
			})
			r.Group(func(r chi.Router) {
				r.Use(s.rateLimitUser("iap", 30, time.Minute), s.rateLimitUser("iap_h", 300, time.Hour))
				r.Post("/iap/apple", s.postApplePurchase)
				r.Post("/iap/google", s.postGooglePurchase)
			})
			// Invites, share links, shared clips (wave 3: referral.go, links.go).
			r.Get("/referral", s.getReferral)
			r.With(s.rateLimitUser("redeem", 10, time.Hour), s.rateLimitIP("redeem_ip", 30, time.Hour)).Post("/referral/redeem", s.postRedeem)
			r.With(s.rateLimitUser("links", 30, time.Minute), s.rateLimitUser("links_d", 300, 24*time.Hour), s.rateLimitIP("links_ip", 600, time.Hour)).
				Post("/links", s.postLink)
			r.Get("/clips/{id}", s.getClip)
			// Channel vote + unavailable videos (wave 3, channelvote.go).
			r.Get("/channel-vote", s.getChannelVote)
			r.With(s.rateLimitUser("chsuggest", 10, 24*time.Hour)).Post("/channel-vote/suggestions", s.postChannelSuggestion)
			r.With(s.rateLimitUser("chvote", 60, time.Minute)).Put("/channel-vote/suggestions/{id}/vote", s.putChannelVote)
			r.With(s.rateLimitUser("chvote", 60, time.Minute)).Delete("/channel-vote/suggestions/{id}/vote", s.deleteChannelVote)
			r.With(s.rateLimitUser("unavailable", 30, time.Hour)).Post("/videos/{id}/unavailable", s.postVideoUnavailable)
		})
	})

	// Store server notifications (public; signed by Apple / authenticated by Pub/Sub).
	r.With(s.rateLimitIP("store_webhooks", 3000, time.Minute)).Post("/webhooks/apple", s.appleNotification)
	r.With(s.rateLimitIP("store_webhooks", 3000, time.Minute)).Post("/webhooks/google", s.googleNotification)

	// Invite and share link landing pages, and the files that let the apps open them
	// (wave 3, landing.go). The web hosting rewrites these paths to the API.
	r.Group(func(r chi.Router) {
		r.Use(s.rateLimitIP("landing", 300, time.Minute))
		r.Get("/i/{code}", s.inviteLanding)
		r.Get("/s/{id}", s.shareLanding)
		r.Get("/.well-known/apple-app-site-association", s.appleAppSiteAssociation)
		r.Get("/.well-known/assetlinks.json", s.assetLinks)
	})

	// YouTube WebSub hub callbacks (public; pushes are HMAC-verified per channel).
	r.Route("/webhooks/youtube/websub", func(r chi.Router) {
		r.Use(s.rateLimitIP("websub", 1200, time.Minute))
		r.Get("/", s.websubVerify)
		r.Post("/", s.websubPush)
	})

	// Home-network edge agent (audio + STT). Bearer EDGE_TOKEN.
	r.Route("/internal/edge", func(r chi.Router) {
		r.Use(s.edgeAuth)
		r.Post("/lease", s.edgeLease)
		r.Post("/jobs/{id}/transcript", s.edgeTranscript)
		r.Post("/jobs/{id}/fail", s.edgeFail)
	})
	return r
}

func (s *Server) ready(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 2*time.Second)
	defer cancel()
	if err := s.Store.Pool.Ping(ctx); err != nil {
		writeErr(w, http.StatusServiceUnavailable, "db_unavailable", "database not reachable")
		return
	}
	if err := s.Redis.Ping(ctx).Err(); err != nil {
		writeErr(w, http.StatusServiceUnavailable, "redis_unavailable", "redis not reachable")
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "ready"})
}

// ---------------------------------------------------------------- middleware

type ctxKey int

const (
	ctxUser ctxKey = iota
	ctxIdentity
)

// userSeenEvery is how stale users.last_seen_at may get before a cache miss writes it.
const userSeenEvery = 10 * time.Minute

// Caller is the authenticated user of a request.
type Caller struct {
	ID       uuid.UUID
	Identity store.Identity
	DeviceID string
	Platform string
	Version  string
}

func caller(r *http.Request) Caller { return r.Context().Value(ctxUser).(Caller) }

func bearer(r *http.Request) string {
	h := r.Header.Get("Authorization")
	if t, ok := strings.CutPrefix(h, "Bearer "); ok {
		return strings.TrimSpace(t)
	}
	return ""
}

func (s *Server) authenticate(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		tok := bearer(r)
		if tok == "" {
			writeErr(w, http.StatusUnauthorized, "unauthenticated", "missing bearer token")
			return
		}
		id, err := s.Verifier.Verify(r.Context(), tok)
		if err != nil {
			writeErr(w, http.StatusUnauthorized, "unauthenticated", "invalid or expired token")
			return
		}
		c := Caller{Identity: id, DeviceID: clip(r.Header.Get("X-Device-Id"), 64),
			Platform: clip(r.Header.Get("X-Platform"), 16), Version: clip(r.Header.Get("X-App-Version"), 32)}
		key := id.FirebaseUID + "|" + id.Provider + "|" + id.Email
		if uid, ok := s.users.get(key); ok {
			c.ID = uid
		} else {
			// Concurrent first requests of one user share a single lookup, and the
			// lookup only writes when something changed or last_seen_at is stale.
			v, err, _ := s.userLoads.Do(key, func() (any, error) {
				uid, err := s.Store.ResolveUser(context.WithoutCancel(r.Context()), id, userSeenEvery)
				if err == nil {
					s.users.put(key, uid)
				}
				return uid, err
			})
			if err != nil {
				s.Log.Error("resolve user", "err", err)
				writeErr(w, http.StatusInternalServerError, "internal", "could not load user")
				return
			}
			c.ID = v.(uuid.UUID)
		}
		// Each device's last use is recorded every few minutes (Premium devices unused
		// for 60 days lose their slot, so every device must be seen, not only the one
		// that filled the user cache). A device id sent without the install key it is
		// bound to (X-Device-Key) does not name that device: the request has none.
		if c.DeviceID != "" {
			keyHash := store.DeviceKeyHash(clip(r.Header.Get("X-Device-Key"), 128))
			dk := c.ID.String() + "|" + c.DeviceID + "|" + hex.EncodeToString(keyHash)
			switch {
			case s.deviceSeen.seen(dk):
			case s.deviceBadKey.seen(dk):
				c.DeviceID = ""
			default:
				ok, err := s.Store.SeenDevice(r.Context(), c.ID, c.DeviceID, keyHash, c.Platform, clip(r.Header.Get("X-Device-Name"), 64), c.Version)
				switch {
				case err != nil:
					s.Log.Warn("touch device", "err", err)
				case ok:
					s.deviceSeen.put(dk, c.ID)
				default:
					s.deviceBadKey.put(dk, c.ID)
					c.DeviceID = ""
				}
			}
		}
		ctx := context.WithValue(r.Context(), ctxUser, c)
		next.ServeHTTP(w, r.WithContext(withAccessMemo(ctx)))
	})
}

func (s *Server) edgeAuth(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if s.Cfg.EdgeToken == "" || !constantTimeEq(bearer(r), s.Cfg.EdgeToken) {
			writeErr(w, http.StatusUnauthorized, "unauthenticated", "bad edge token")
			return
		}
		next.ServeHTTP(w, r)
	})
}

// rateLimitIP is a fixed-window limiter in Redis keyed by client IP (the count and its
// expiry are set atomically, see ratelimit.Incr). It fails open if
// Redis is down: availability matters more than strict limits for these endpoints.
func (s *Server) rateLimitIP(name string, limit int64, window time.Duration) func(http.Handler) http.Handler {
	return s.rateLimit(name, limit, window, func(r *http.Request) string { return clientIP(r) })
}

func (s *Server) rateLimitUser(name string, limit int64, window time.Duration) func(http.Handler) http.Handler {
	return s.rateLimit(name, limit, window, func(r *http.Request) string { return caller(r).ID.String() })
}

func (s *Server) rateLimit(name string, limit int64, window time.Duration, keyOf func(*http.Request) string) func(http.Handler) http.Handler {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			bucket := time.Now().Unix() / int64(window.Seconds())
			key := "rl:" + name + ":" + keyOf(r) + ":" + itoa64(bucket)
			n, err := ratelimit.Incr(r.Context(), s.Redis, key, window+time.Second)
			if err == nil {
				if n > limit {
					w.Header().Set("Retry-After", itoa64(int64(window.Seconds())))
					writeErr(w, http.StatusTooManyRequests, "rate_limited", "too many requests")
					return
				}
			}
			next.ServeHTTP(w, r)
		})
	}
}

func (s *Server) recoverer(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer func() {
			if rec := recover(); rec != nil && rec != http.ErrAbortHandler {
				s.Log.Error("panic", "err", rec, "path", r.URL.Path, "stack", string(debug.Stack()))
				writeErr(w, http.StatusInternalServerError, "internal", "internal error")
			}
		}()
		next.ServeHTTP(w, r)
	})
}

func (s *Server) logRequests(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		ww := middleware.NewWrapResponseWriter(w, r.ProtoMajor)
		next.ServeHTTP(ww, r)
		lvl := slog.LevelInfo
		if ww.Status() >= 500 {
			lvl = slog.LevelError
		}
		s.Log.Log(r.Context(), lvl, "http", "method", r.Method, "path", r.URL.Path, "status", ww.Status(),
			"ms", time.Since(start).Milliseconds(), "bytes", ww.BytesWritten(), "req_id", middleware.GetReqID(r.Context()))
	})
}

func (s *Server) cors(next http.Handler) http.Handler {
	allowed := map[string]bool{}
	for _, o := range s.Cfg.CORSOrigins {
		allowed[o] = true
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		origin := r.Header.Get("Origin")
		if origin != "" && (allowed[origin] || allowed["*"]) {
			w.Header().Set("Access-Control-Allow-Origin", origin)
			w.Header().Set("Vary", "Origin")
			w.Header().Set("Access-Control-Allow-Headers", "Authorization, Content-Type, X-Device-Id, X-Device-Key, X-Platform, X-App-Version, X-Device-Name")
			w.Header().Set("Access-Control-Allow-Methods", "GET, POST, PUT, PATCH, DELETE, OPTIONS")
			// The web app reads today's translation count from these (wave 3).
			w.Header().Set("Access-Control-Expose-Headers", "X-Translations-Used, X-Translations-Limit, X-Translations-Bonus")
			w.Header().Set("Access-Control-Max-Age", "600")
		}
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		next.ServeHTTP(w, r)
	})
}

// ---------------------------------------------------------------- helpers

type apiError struct {
	Error struct {
		Code    string `json:"code"`
		Message string `json:"message"`
	} `json:"error"`
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func writeErr(w http.ResponseWriter, status int, code, msg string) {
	var e apiError
	e.Error.Code, e.Error.Message = code, msg
	writeJSON(w, status, e)
}

func (s *Server) internal(w http.ResponseWriter, r *http.Request, err error) {
	if errors.Is(err, context.Canceled) {
		return
	}
	s.Log.Error("request failed", "err", err, "path", r.URL.Path, "req_id", middleware.GetReqID(r.Context()))
	writeErr(w, http.StatusInternalServerError, "internal", "internal error")
}

func decode(w http.ResponseWriter, r *http.Request, max int64, v any) bool {
	r.Body = http.MaxBytesReader(w, r.Body, max)
	dec := json.NewDecoder(r.Body)
	dec.DisallowUnknownFields()
	if err := dec.Decode(v); err != nil {
		writeErr(w, http.StatusBadRequest, "bad_request", "invalid JSON body: "+clip(err.Error(), 200))
		return false
	}
	return true
}

// realIP replaces RemoteAddr with the client address forwarded by a trusted proxy.
// Headers from anyone else are ignored.
func (s *Server) realIP(next http.Handler) http.Handler {
	trusted := func(ip net.IP) bool {
		for _, n := range s.Cfg.TrustedProxies {
			if ip != nil && n.Contains(ip) {
				return true
			}
		}
		return false
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		host, _, err := net.SplitHostPort(r.RemoteAddr)
		if err != nil || !trusted(net.ParseIP(host)) {
			next.ServeHTTP(w, r)
			return
		}
		client := ""
		if v := strings.TrimSpace(r.Header.Get("CF-Connecting-IP")); net.ParseIP(v) != nil {
			client = v
		} else {
			// Walk X-Forwarded-For from the right, skipping our own proxies: the first
			// untrusted hop is the client as seen by the edge we trust.
			hops := strings.Split(r.Header.Get("X-Forwarded-For"), ",")
			for i := len(hops) - 1; i >= 0; i-- {
				ip := net.ParseIP(strings.TrimSpace(hops[i]))
				if ip == nil {
					break
				}
				client = ip.String()
				if !trusted(ip) {
					break
				}
			}
		}
		if client != "" {
			r.RemoteAddr = net.JoinHostPort(client, "0")
		}
		next.ServeHTTP(w, r)
	})
}

func clientIP(r *http.Request) string {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return r.RemoteAddr
	}
	return host
}

func clip(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n]
}
