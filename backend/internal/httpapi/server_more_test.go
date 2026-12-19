package httpapi

import (
	"context"
	"net"
	"net/http"
	"strings"
	"testing"
	"time"
)

func TestHealthz(t *testing.T) {
	e := setup(t)
	var out map[string]string
	if code := e.do("GET", "/healthz", "", nil, &out); code != 200 || out["status"] != "ok" {
		t.Fatalf("healthz: %d %v", code, out)
	}
}

func TestAuthUserStoreFailure(t *testing.T) {
	e := setup(t)
	e.exec(`ALTER TABLE users RENAME TO users_gone`)
	if code, _, b := e.raw("GET", "/v1/me", "dev:newcomer", "", nil); code != 500 || errCode(b) != "internal" {
		t.Fatalf("resolve user: %d %s", code, b)
	}
}

// A device id sent with the wrong install key names no device: the request is served
// without one (and the refusal is remembered, so the store is not asked again).
func TestDeviceKeyMismatch(t *testing.T) {
	e := setup(t)
	const tok = "dev:devkey"
	key := func(k string) map[string]string {
		return map[string]string{"X-Device-Id": "phone-1", "X-Device-Key": k}
	}
	if code, _, _ := e.raw("GET", "/v1/me", tok, "", key(strings.Repeat("a", 32))); code != 200 {
		t.Fatalf("bind: %d", code)
	}
	e.grantPremium(tok, time.Hour)
	for i := range 2 { // the second answer comes from the remembered refusal
		if code, _, b := e.raw("POST", "/v1/me/devices/claim", tok, "", key(strings.Repeat("b", 32))); code != 400 || errCode(b) != "no_device" {
			t.Fatalf("wrong key %d: %d %s", i, code, b)
		}
	}
}

// Recording that a device was seen is best effort.
func TestTouchDeviceFailure(t *testing.T) {
	e := setup(t)
	defer e.failWrites("user_devices", "INSERT OR UPDATE")()
	if code, _, b := e.raw("GET", "/v1/me", "dev:touchfail", "", map[string]string{"X-Device-Id": "phone-2"}); code != 200 {
		t.Fatalf("me: %d %s", code, b)
	}
}

// Behind trusted proxies the client is the first untrusted hop of X-Forwarded-For.
func TestRealIPForwardedFor(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	_, lo, _ := net.ParseCIDR("127.0.0.0/8")
	_, private, _ := net.ParseCIDR("10.0.0.0/8")
	e.api.Cfg.TrustedProxies = []*net.IPNet{lo, private}
	for _, c := range []struct{ xff, want string }{
		{"203.0.113.7, 10.1.2.3", "203.0.113.7"},
		{"198.51.100.1, 203.0.113.8, 10.0.0.9", "203.0.113.8"},
		{"10.0.0.5", "10.0.0.5"},
		{"not-an-ip", "127.0.0.1"},
	} {
		e.rdb.FlushDB(ctx)
		req, _ := http.NewRequest("GET", e.srv.URL+"/v1/videos/vid00000001/subtitles", nil)
		req.Header.Set("X-Forwarded-For", c.xff)
		resp, err := http.DefaultClient.Do(req)
		must(t, err)
		resp.Body.Close()
		keys, _ := e.rdb.Keys(ctx, "rl:subs_anon:*").Result()
		if len(keys) != 1 || !strings.HasPrefix(keys[0], "rl:subs_anon:"+c.want+":") {
			t.Errorf("%q: keys %v, want client %s", c.xff, keys, c.want)
		}
	}
}
