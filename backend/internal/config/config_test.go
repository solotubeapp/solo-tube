package config

import (
	"net"
	"strings"
	"testing"
	"time"
)

func TestShareConfig(t *testing.T) {
	t.Setenv("APP_ENV", "prod")
	c, err := Load()
	if err != nil {
		t.Fatal(err)
	}
	if c.ShareBaseURL != "https://solotube-preview.web.app" || c.ShareImageURL != "https://solotube-preview.web.app/og/share.png" ||
		c.IOSBundleID != "com.solotube.soloTube" || c.AndroidPackage != "com.solotube.solo_tube" || c.AppleTeamID != "" || len(c.AndroidCertSHA256) != 0 {
		t.Fatalf("defaults: %+v", c)
	}
	t.Setenv("SHARE_BASE_URL", "https://watchsolotube.com/")
	t.Setenv("ANDROID_CERT_SHA256", "AA:BB, CC:DD")
	if c, err = Load(); err != nil || c.ShareBaseURL != "https://watchsolotube.com" || c.ShareImageURL != "https://watchsolotube.com/og/share.png" ||
		len(c.AndroidCertSHA256) != 2 || c.AndroidCertSHA256[1] != "CC:DD" {
		t.Fatalf("custom: %v %+v", err, c)
	}
	for _, bad := range []string{"watchsolotube.com", "http://watchsolotube.com", "https://"} {
		t.Setenv("SHARE_BASE_URL", bad)
		if _, err := Load(); err == nil {
			t.Errorf("SHARE_BASE_URL=%q accepted", bad)
		}
	}
	// Local development may use plain http.
	t.Setenv("APP_ENV", "dev")
	t.Setenv("SHARE_BASE_URL", "http://localhost:8080")
	if _, err := Load(); err != nil {
		t.Errorf("dev http base: %v", err)
	}
}

// Review #5: an OIDC audience alone lets any Google service account push RTDNs.
func TestRTDNNeedsServiceAccountEmail(t *testing.T) {
	t.Setenv("APP_ENV", "prod")
	t.Setenv("GOOGLE_RTDN_AUDIENCE", "https://api.example/webhooks/google")
	if _, err := Load(); err == nil {
		t.Fatal("GOOGLE_RTDN_AUDIENCE without GOOGLE_RTDN_EMAIL accepted")
	}
	t.Setenv("GOOGLE_RTDN_EMAIL", "rtdn@proj.iam.gserviceaccount.com")
	if _, err := Load(); err != nil {
		t.Fatal(err)
	}
}

// Review #16: sandbox App Store purchases grant Premium only when explicitly allowed.
func TestAppleSandboxIsOptIn(t *testing.T) {
	t.Setenv("APP_ENV", "prod")
	if c, err := Load(); err != nil || c.AppleAllowSandbox {
		t.Fatalf("default: %v %v", c.AppleAllowSandbox, err)
	}
	t.Setenv("APPLE_ALLOW_SANDBOX", "true")
	if c, err := Load(); err != nil || !c.AppleAllowSandbox {
		t.Fatalf("explicit: %v %v", c.AppleAllowSandbox, err)
	}
}

// Final review #3, #10, #33, #34: retention, feed cache, subtitle caps, Apple revocation.
func TestRetentionAndAbuseDefaults(t *testing.T) {
	t.Setenv("APP_ENV", "prod")
	c, err := Load()
	if err != nil {
		t.Fatal(err)
	}
	if c.EventsRetentionDays != 400 || c.RecRequestsRetentionDays != 90 || c.RecLogSample != 0.05 || c.FeedCacheTTL.Minutes() != 5 ||
		c.SubtitleVideosPerUserDay != 300 || c.SubtitleVideosPerIPDay != 3000 || c.AppleSignInKeyID != "" {
		t.Fatalf("defaults: %+v", c)
	}
	for k, v := range map[string]string{"EVENTS_RETENTION_DAYS": "10", "REC_REQUESTS_RETENTION_DAYS": "-1", "REC_LOG_SAMPLE": "1.5",
		"SUBTITLE_VIDEOS_PER_USER_DAY": "0", "APPLE_SIGNIN_KEY_ID": "KEY"} {
		t.Run(k, func(t *testing.T) {
			t.Setenv(k, v)
			if _, err := Load(); err == nil {
				t.Errorf("%s=%s accepted", k, v)
			}
		})
	}
	t.Setenv("EVENTS_RETENTION_DAYS", "0") // keep forever
	t.Setenv("APPLE_SIGNIN_KEY_ID", "KEY")
	t.Setenv("APPLE_SIGNIN_KEY_FILE", "/secrets/apple.p8")
	t.Setenv("APPLE_TEAM_ID", "TEAM")
	if c, err = Load(); err != nil || c.EventsRetentionDays != 0 || len(c.AppleSignInClientIDs) != 1 || c.AppleSignInClientIDs[0] != "com.solotube.soloTube" {
		t.Fatalf("custom: %v %+v", err, c.AppleSignInClientIDs)
	}
}

func TestValidation(t *testing.T) {
	t.Setenv("APP_ENV", "prod")
	t.Setenv("DATABASE_URL", "") // empty means the default, never a missing value
	cases := []struct{ k, v, want string }{
		{"APPLE_APP_ID", "com.solotube", "APPLE_APP_ID"},
		{"GOOGLE_RTDN_TOKEN", "short", "GOOGLE_RTDN_TOKEN"},
		{"TRUSTED_PROXY_CIDRS", "10.0.0.0/8, nonsense", "TRUSTED_PROXY_CIDRS"},
		{"AUTH_DEV_BYPASS", "true", "AUTH_DEV_BYPASS"},
	}
	for _, c := range cases {
		t.Run(c.k, func(t *testing.T) {
			t.Setenv(c.k, c.v)
			if _, err := Load(); err == nil || !strings.Contains(err.Error(), c.want) {
				t.Fatalf("%s=%q: %v", c.k, c.v, err)
			}
		})
	}
	t.Run("websub secret", func(t *testing.T) {
		t.Setenv("PUBLIC_BASE_URL", "https://api.example/")
		t.Setenv("WEBSUB_SECRET", "short")
		if _, err := Load(); err == nil || !strings.Contains(err.Error(), "WEBSUB_SECRET") {
			t.Fatal(err)
		}
		t.Setenv("WEBSUB_SECRET", strings.Repeat("s", 32))
		if c, err := Load(); err != nil || c.PublicBaseURL != "https://api.example" {
			t.Fatal(c.PublicBaseURL, err)
		}
	})
	t.Setenv("APPLE_APP_ID", "1234567890")
	t.Setenv("GOOGLE_RTDN_TOKEN", strings.Repeat("t", 32))
	t.Setenv("TRUSTED_PROXY_CIDRS", "10.0.0.0/8,192.168.1.0/24")
	t.Setenv("FEED_CACHE_TTL", "90s")
	c, err := Load()
	if err != nil {
		t.Fatal(err)
	}
	if c.AppleAppID != 1234567890 || len(c.TrustedProxies) != 2 || !c.TrustedProxies[1].Contains(net.ParseIP("192.168.1.7")) ||
		c.FeedCacheTTL != 90*time.Second || c.DatabaseURL == "" || c.RedisURL == "" {
		t.Fatalf("%+v", c)
	}
	t.Setenv("APP_ENV", "dev")
	t.Setenv("AUTH_DEV_BYPASS", "true")
	if c, err := Load(); err != nil || !c.AuthDevBypass {
		t.Fatal(c.AuthDevBypass, err)
	}
}
