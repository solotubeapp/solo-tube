// Package config reads every runtime setting from environment variables.
// Nothing is hard-coded so the same image runs locally, on GCP and on Hetzner.
package config

import (
	"fmt"
	"net"
	"net/url"
	"os"
	"strconv"
	"strings"
	"time"
)

// Config is the full runtime configuration shared by all binaries.
type Config struct {
	Env         string // dev | staging | prod
	HTTPAddr    string
	DatabaseURL string
	RedisURL    string

	// Firebase project used to verify ID tokens (and mint custom tokens for email OTP).
	FirebaseProjectID string
	// AuthDevBypass lets requests authenticate with "Bearer dev:<uid>". Only honoured when Env == "dev".
	AuthDevBypass bool

	YouTubeAPIKey string
	GeminiAPIKey  string
	GroqAPIKey    string

	TranslateModel string // primary subtitle translation model
	ReviewModel    string // meaning-check / editor pass
	ClassifyModel  string // topics, level, tags
	DictModel      string // dictionary entries for tapped words
	ExplainModel   string // AI explain (wave 2)
	EmbedModel     string

	// Shared secret for the home-network edge agent that fetches audio and runs STT.
	EdgeToken string

	// SMTP for the email one-time code. Empty host = codes are only logged (dev).
	SMTPHost     string
	SMTPPort     int
	SMTPUser     string
	SMTPPassword string
	MailFrom     string

	// AudioBaseURL is where the pre-generated pronunciation clips are served from: an
	// S3-compatible bucket behind the CDN, e.g. https://cdn.watchsolotube.com/audio
	// (objects keep the manifest's paths: v1/<slug>/us.mp3). Used by stctl import-pronunciation.
	AudioBaseURL string

	PublicCacheMaxAge time.Duration // Cache-Control max-age for public JSON (subtitles, dictionary)
	CORSOrigins       []string
	// New-video notifications (wave 2). PublicBaseURL is where YouTube's WebSub hub
	// reaches /webhooks/youtube/websub; empty (or no WebSubSecret) = RSS polling only.
	PublicBaseURL string
	WebSubSecret  string
	WebSubHub     string
	// PushEnabled sends pushes through FCM (needs service-account credentials).
	PushEnabled bool

	// Share links and invites (wave 3). ShareBaseURL is the public site that serves the
	// web app and the /i/<code> and /s/<id> landing pages (the hosting rewrites those
	// paths and /.well-known/ to this API). Store URLs and app ids are optional until
	// the apps are published; empty values hide the matching button or file.
	ShareBaseURL      string
	ShareImageURL     string   // default link-preview image (Open Graph) for cards without a video
	AppStoreURL       string   // App Store page of the iOS app
	IOSAppStoreID     string   // numeric App Store id (Safari's Smart App Banner)
	PlayStoreURL      string   // Google Play page of the Android app
	AppleTeamID       string   // Apple developer team id (apple-app-site-association)
	IOSBundleID       string   // iOS bundle id (apple-app-site-association)
	AndroidPackage    string   // Android application id (assetlinks.json)
	AndroidCertSHA256 []string // SHA-256 fingerprints of the Android signing certificates (assetlinks.json)
	// Seasonal themes (wave 3). SeasonalThemes=false is a hard kill switch (no pack is
	// ever served); the admin switches in the database (stctl theme ...) act within it.
	// ThemeMaxAge is the Cache-Control max-age of GET /v1/config/theme: how long a
	// switch takes, at most, to reach apps through CDNs and HTTP caches.
	SeasonalThemes bool
	ThemeMaxAge    time.Duration

	// TrustedProxies are the load balancer / CDN networks whose forwarding headers
	// (CF-Connecting-IP, X-Forwarded-For) are believed. Anyone else's are ignored, so
	// per-IP rate limits cannot be dodged by setting a header.
	TrustedProxies []*net.IPNet

	// In-App Purchase (wave 3). Every store setting is optional: without it the
	// matching endpoint answers 503 iap_unavailable.
	IAPProductIDs []string // subscription product ids sold in the app (both stores)
	// App Store: the app's bundle id turns on StoreKit 2 transaction verification and
	// App Store Server Notifications V2 (/webhooks/apple). AppleAppID is the numeric App
	// Store id (checked on production notifications). AppleAllowSandbox (default off)
	// lets sandbox / TestFlight purchases grant Premium: needed while App Review tests
	// purchases against production. The In-App Purchase key (key id,
	// issuer id, .p8 file) additionally lets the server ask the App Store Server API for
	// the subscription's renewal state.
	AppleBundleID     string
	AppleAppID        int64
	AppleAllowSandbox bool
	AppleIAPKeyID     string
	AppleIAPIssuerID  string
	AppleIAPKeyFile   string
	// Google Play: package name + a service-account JSON key with access to the Play
	// Developer API turn on /v1/iap/google and RTDN (/webhooks/google). The RTDN push
	// subscription must be authenticated: its OIDC audience and service account email
	// (both required), or, without OIDC, a shared token in the push URL (?token=).
	GooglePlayPackage     string
	GooglePlayCredentials string
	GoogleRTDNAudience    string
	GoogleRTDNEmail       string
	GoogleRTDNToken       string

	// Sign in with Apple token revocation on account deletion (App Store guideline
	// 5.1.1(v)). With a Sign in with Apple key (key id + .p8 file) and APPLE_TEAM_ID,
	// DELETE /v1/me of an account that used Apple must carry a fresh authorization code,
	// which the server exchanges and revokes at appleid.apple.com. ClientIDs are the
	// bundle id / Services ids the app signs in with (the first is the default).
	AppleSignInClientIDs []string
	AppleSignInKeyID     string
	AppleSignInKeyFile   string

	// Retention of the append-only logs, in days (0 keeps everything). Whole monthly
	// partitions are dropped by the hourly maintenance job once all their rows are older.
	EventsRetentionDays      int
	RecRequestsRetentionDays int
	// RecLogSample is the share of For You / Clips lists logged to rec_requests (0..1).
	RecLogSample float64
	// FeedCacheTTL is how long a learner's ranked For You list is reused for a fresh
	// first page (Home opens, pull to refresh) before it is ranked again; follows,
	// feedback, finished videos and profile changes drop it at once. 0 turns it off.
	FeedCacheTTL time.Duration

	// Subtitles (GET /v1/videos/{id}/subtitles). Requests without a token get a short
	// preview only; signed-in learners (guests included) get the whole track, for at
	// most this many different videos a day per account and per IP.
	SubtitleVideosPerUserDay int
	SubtitleVideosPerIPDay   int
}

// Load reads the configuration from the environment and validates required values.
func Load() (Config, error) {
	c := Config{
		Env:               get("APP_ENV", "prod"), // fail safe: dev features need an explicit APP_ENV=dev
		HTTPAddr:          get("HTTP_ADDR", ":8080"),
		DatabaseURL:       get("DATABASE_URL", "postgres://solotube:solotube@localhost:5432/solotube?sslmode=disable"),
		RedisURL:          get("REDIS_URL", "redis://localhost:6379/0"),
		FirebaseProjectID: get("FIREBASE_PROJECT_ID", "solotube-app"),
		AuthDevBypass:     getBool("AUTH_DEV_BYPASS", false),
		YouTubeAPIKey:     os.Getenv("YOUTUBE_API_KEY"),
		GeminiAPIKey:      os.Getenv("GEMINI_API_KEY"),
		GroqAPIKey:        os.Getenv("GROQ_API_KEY"),
		TranslateModel:    get("TRANSLATE_MODEL", "gemini-3.1-flash-lite"),
		ReviewModel:       get("REVIEW_MODEL", "gemini-3.1-flash-lite"),
		ClassifyModel:     get("CLASSIFY_MODEL", "gemini-3.1-flash-lite"),
		DictModel:         get("DICT_MODEL", "gemini-3.1-flash-lite"),
		ExplainModel:      get("EXPLAIN_MODEL", "gemini-3.1-flash-lite"),
		EmbedModel:        get("EMBED_MODEL", "gemini-embedding-001"),
		EdgeToken:         os.Getenv("EDGE_TOKEN"),
		SMTPHost:          os.Getenv("SMTP_HOST"),
		SMTPPort:          getInt("SMTP_PORT", 587),
		SMTPUser:          os.Getenv("SMTP_USER"),
		SMTPPassword:      os.Getenv("SMTP_PASSWORD"),
		MailFrom:          get("MAIL_FROM", "Solo Tube <no-reply@watchsolotube.com>"),
		AudioBaseURL:      os.Getenv("AUDIO_BASE_URL"),
		PublicCacheMaxAge: getDuration("PUBLIC_CACHE_MAX_AGE", 10*time.Minute),
		CORSOrigins:       getList("CORS_ORIGINS", nil),
		PublicBaseURL:     strings.TrimRight(os.Getenv("PUBLIC_BASE_URL"), "/"),
		WebSubSecret:      os.Getenv("WEBSUB_SECRET"),
		WebSubHub:         get("WEBSUB_HUB", "https://pubsubhubbub.appspot.com/subscribe"),
		PushEnabled:       getBool("PUSH_ENABLED", false),

		IAPProductIDs:         getList("IAP_PRODUCT_IDS", []string{"solotube.premium.6m", "solotube.premium.12m"}),
		AppleBundleID:         os.Getenv("APPLE_BUNDLE_ID"),
		AppleAllowSandbox:     getBool("APPLE_ALLOW_SANDBOX", false),
		AppleIAPKeyID:         os.Getenv("APPLE_IAP_KEY_ID"),
		AppleIAPIssuerID:      os.Getenv("APPLE_IAP_ISSUER_ID"),
		AppleIAPKeyFile:       os.Getenv("APPLE_IAP_KEY_FILE"),
		GooglePlayPackage:     os.Getenv("GOOGLE_PLAY_PACKAGE"),
		GooglePlayCredentials: os.Getenv("GOOGLE_PLAY_CREDENTIALS"),
		GoogleRTDNAudience:    os.Getenv("GOOGLE_RTDN_AUDIENCE"),
		GoogleRTDNEmail:       os.Getenv("GOOGLE_RTDN_EMAIL"),
		GoogleRTDNToken:       os.Getenv("GOOGLE_RTDN_TOKEN"),
		ShareBaseURL:          strings.TrimRight(get("SHARE_BASE_URL", "https://solotube-preview.web.app"), "/"),
		ShareImageURL:         os.Getenv("SHARE_IMAGE_URL"),
		AppStoreURL:           os.Getenv("APP_STORE_URL"),
		IOSAppStoreID:         os.Getenv("IOS_APP_STORE_ID"),
		PlayStoreURL:          get("PLAY_STORE_URL", "https://play.google.com/store/apps/details?id=com.solotube.solo_tube"),
		AppleTeamID:           os.Getenv("APPLE_TEAM_ID"),
		IOSBundleID:           get("IOS_BUNDLE_ID", "com.solotube.soloTube"),
		AndroidPackage:        get("ANDROID_PACKAGE", "com.solotube.solo_tube"),
		AndroidCertSHA256:     getList("ANDROID_CERT_SHA256", nil),
		SeasonalThemes:        getBool("SEASONAL_THEMES", true),
		ThemeMaxAge:           getDuration("THEME_MAX_AGE", 5*time.Minute),

		AppleSignInClientIDs:     getList("APPLE_SIGNIN_CLIENT_IDS", nil),
		AppleSignInKeyID:         os.Getenv("APPLE_SIGNIN_KEY_ID"),
		AppleSignInKeyFile:       os.Getenv("APPLE_SIGNIN_KEY_FILE"),
		EventsRetentionDays:      getInt("EVENTS_RETENTION_DAYS", 400),
		RecRequestsRetentionDays: getInt("REC_REQUESTS_RETENTION_DAYS", 90),
		RecLogSample:             getFloat("REC_LOG_SAMPLE", 0.05),
		FeedCacheTTL:             getDuration("FEED_CACHE_TTL", 5*time.Minute),
		SubtitleVideosPerUserDay: getInt("SUBTITLE_VIDEOS_PER_USER_DAY", 300),
		SubtitleVideosPerIPDay:   getInt("SUBTITLE_VIDEOS_PER_IP_DAY", 3000),
	}
	if c.AppleSignInKeyID != "" || c.AppleSignInKeyFile != "" {
		if c.AppleSignInKeyID == "" || c.AppleSignInKeyFile == "" || c.AppleTeamID == "" {
			return c, fmt.Errorf("Sign in with Apple revocation needs APPLE_SIGNIN_KEY_ID, APPLE_SIGNIN_KEY_FILE and APPLE_TEAM_ID together")
		}
		if len(c.AppleSignInClientIDs) == 0 {
			c.AppleSignInClientIDs = []string{c.IOSBundleID}
		}
	}
	if c.EventsRetentionDays < 0 || c.RecRequestsRetentionDays < 0 {
		return c, fmt.Errorf("EVENTS_RETENTION_DAYS and REC_REQUESTS_RETENTION_DAYS must be >= 0 (0 keeps everything)")
	}
	if c.EventsRetentionDays > 0 && c.EventsRetentionDays < 31 {
		// The trending, popularity and streak jobs read the last weeks of events.
		return c, fmt.Errorf("EVENTS_RETENTION_DAYS must be at least 31 (or 0)")
	}
	if c.RecLogSample < 0 || c.RecLogSample > 1 {
		return c, fmt.Errorf("REC_LOG_SAMPLE must be between 0 and 1")
	}
	if c.SubtitleVideosPerUserDay < 1 || c.SubtitleVideosPerIPDay < 1 {
		return c, fmt.Errorf("SUBTITLE_VIDEOS_PER_USER_DAY and SUBTITLE_VIDEOS_PER_IP_DAY must be positive")
	}
	if v := os.Getenv("APPLE_APP_ID"); v != "" {
		id, err := strconv.ParseInt(v, 10, 64)
		if err != nil {
			return c, fmt.Errorf("APPLE_APP_ID must be the numeric App Store id")
		}
		c.AppleAppID = id
	}
	if c.GoogleRTDNAudience != "" && c.GoogleRTDNEmail == "" {
		// Any Google account can mint an ID token for any audience.
		return c, fmt.Errorf("GOOGLE_RTDN_EMAIL (the push subscription's service account) is required with GOOGLE_RTDN_AUDIENCE")
	}
	if c.GoogleRTDNToken != "" && len(c.GoogleRTDNToken) < 32 {
		return c, fmt.Errorf("GOOGLE_RTDN_TOKEN must be at least 32 characters")
	}
	if c.ShareImageURL == "" {
		c.ShareImageURL = c.ShareBaseURL + "/og/share.png"
	}
	if u, err := url.Parse(c.ShareBaseURL); err != nil || u.Host == "" || (u.Scheme != "https" && c.Env != "dev") {
		return c, fmt.Errorf("SHARE_BASE_URL must be an absolute https URL")
	}
	for _, cidr := range getList("TRUSTED_PROXY_CIDRS", nil) {
		_, n, err := net.ParseCIDR(cidr)
		if err != nil {
			return c, fmt.Errorf("TRUSTED_PROXY_CIDRS: %w", err)
		}
		c.TrustedProxies = append(c.TrustedProxies, n)
	}
	if c.Env != "dev" && c.AuthDevBypass {
		return c, fmt.Errorf("AUTH_DEV_BYPASS is only allowed when APP_ENV=dev")
	}
	if c.PublicBaseURL != "" && c.WebSubSecret != "" && len(c.WebSubSecret) < 32 {
		return c, fmt.Errorf("WEBSUB_SECRET must be at least 32 characters")
	}
	if c.DatabaseURL == "" || c.RedisURL == "" {
		return c, fmt.Errorf("DATABASE_URL and REDIS_URL are required")
	}
	return c, nil
}

func get(k, def string) string {
	if v, ok := os.LookupEnv(k); ok && v != "" {
		return v
	}
	return def
}

func getBool(k string, def bool) bool {
	if v, err := strconv.ParseBool(os.Getenv(k)); err == nil {
		return v
	}
	return def
}

func getInt(k string, def int) int {
	if v, err := strconv.Atoi(os.Getenv(k)); err == nil {
		return v
	}
	return def
}

func getFloat(k string, def float64) float64 {
	if v, err := strconv.ParseFloat(os.Getenv(k), 64); err == nil {
		return v
	}
	return def
}

func getDuration(k string, def time.Duration) time.Duration {
	if v, err := time.ParseDuration(os.Getenv(k)); err == nil {
		return v
	}
	return def
}

func getList(k string, def []string) []string {
	v := strings.TrimSpace(os.Getenv(k))
	if v == "" {
		return def
	}
	var out []string
	for _, p := range strings.Split(v, ",") {
		if p = strings.TrimSpace(p); p != "" {
			out = append(out, p)
		}
	}
	return out
}
