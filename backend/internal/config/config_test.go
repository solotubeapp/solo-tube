package config

import "testing"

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
