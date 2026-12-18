// Package config reads every runtime setting from environment variables.
// Nothing is hard-coded so the same image runs locally, on GCP and on Hetzner.
package config

import (
	"fmt"
	"net"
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
		SeasonalThemes:    getBool("SEASONAL_THEMES", true),
		ThemeMaxAge:       getDuration("THEME_MAX_AGE", 5*time.Minute),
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
