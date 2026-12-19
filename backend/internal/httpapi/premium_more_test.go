package httpapi

import (
	"context"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// Outside a routed request (no memo on the context) access still reads the store.
func TestAccessWithoutMemo(t *testing.T) {
	e := setup(t)
	uid := e.grantPremium("dev:nomemo", time.Hour)
	r := httptest.NewRequest("GET", "/", nil)
	r = r.WithContext(context.WithValue(r.Context(), ctxUser, Caller{ID: uid, DeviceID: "phone"}))
	for range 2 {
		if a, err := e.api.access(r); err != nil || !a.Premium || a.Device != store.DeviceOK {
			t.Fatalf("access: %+v %v", a, err)
		}
	}
}

func TestEntitlementStoreFailures(t *testing.T) {
	e := setup(t)
	const tok = "dev:entfail"
	e.grantPremium(tok, time.Hour)
	e.entitlement(tok, "phone")
	get := func(path string) (int, string) {
		code, _, b := e.raw("GET", path, tok, "", map[string]string{"X-Device-Id": "phone"})
		return code, errCode(b)
	}
	restore := e.failQuery("users", "%SELECT bonus_translations FROM users%")
	if code, c := get("/v1/me/entitlement"); code != 500 || c != "internal" {
		t.Fatalf("bonus: %d %s", code, c)
	}
	restore()
	e.exec(`ALTER TABLE subscriptions RENAME TO subscriptions_gone`)
	if code, c := get("/v1/me/entitlement"); code != 500 || c != "internal" {
		t.Fatalf("subscription: %d %s", code, c)
	}
	e.exec(`ALTER TABLE subscriptions_gone RENAME TO subscriptions`)

	restore = e.failQuery("user_devices", "%SELECT device_id, platform, device_name%")
	if code, c := get("/v1/me/devices"); code != 500 || c != "internal" {
		t.Fatalf("devices: %d %s", code, c)
	}
	restore()
	e.exec(`ALTER TABLE device_removals RENAME TO device_removals_gone`)
	if code, c := get("/v1/me/devices"); code != 500 || c != "internal" {
		t.Fatalf("removals: %d %s", code, c)
	}
	e.exec(`ALTER TABLE device_removals_gone RENAME TO device_removals`)
	if code, _ := get("/v1/me/devices"); code != 200 {
		t.Fatalf("restored: %d", code)
	}
}

func TestDeviceRequestValidation(t *testing.T) {
	e := setup(t)
	const tok = "dev:devval"
	uid := e.grantPremium(tok, time.Hour)
	noDevice := map[string]string{"X-Device-Id": ""}
	for _, c := range []struct {
		method, path string
		headers      map[string]string
		code         string
	}{
		{"POST", "/v1/me/devices/claim", noDevice, "no_device"},
		{"DELETE", "/v1/me/devices/" + strings.Repeat("a", 65), nil, "bad_device"},
		{"DELETE", "/v1/me/devices/" + store.DeviceHandle(uid, "x") + "?claim=1", noDevice, "no_device"},
		{"GET", "/v1/me/stats?tz_offset=abc", nil, "bad_tz"},
		{"GET", "/v1/me/stats?days=0", nil, "bad_days"},
	} {
		if code, _, b := e.raw(c.method, c.path, tok, "", c.headers); code != 400 || errCode(b) != c.code {
			t.Errorf("%s %s: %d %s", c.method, c.path, code, b)
		}
	}
}

// A removed device claiming its slot back while the account row cannot be locked.
func TestClaimDeviceStoreFailure(t *testing.T) {
	e := setup(t)
	const tok = "dev:claimfail"
	uid := e.grantPremium(tok, time.Hour)
	e.entitlement(tok, "phone")
	e.entitlement(tok, "tablet")
	if code := e.doFrom("tablet", "DELETE", "/v1/me/devices/"+store.DeviceHandle(uid, "phone"), tok, nil, nil); code != 200 {
		t.Fatalf("remove: %d", code)
	}
	restore := e.failQuery("users", "%SELECT 1 FROM users WHERE id = $1 FOR UPDATE%")
	defer restore()
	if code, _, b := e.raw("POST", "/v1/me/devices/claim", tok, "", map[string]string{"X-Device-Id": "phone"}); code != 500 || errCode(b) != "internal" {
		t.Fatalf("claim: %d %s", code, b)
	}
}

// More devices than slots hold Premium (left by an older limit): removing one and
// claiming its slot still finds the account full, and says so with the device list.
func TestRemoveDeviceOverLimit(t *testing.T) {
	e := setup(t)
	const tok = "dev:overlimit"
	uid := e.grantPremium(tok, time.Hour)
	e.exec(`INSERT INTO user_devices (user_id, device_id, premium_at) SELECT $1, 'old-' || g, now() FROM generate_series(1, 5) g`, uid)
	var lim struct {
		Error   struct{ Code string } `json:"error"`
		Devices struct {
			Devices []any `json:"devices"`
		} `json:"devices"`
	}
	path := "/v1/me/devices/" + store.DeviceHandle(uid, "old-1") + "?claim=1"
	if code := e.doFrom("new", "DELETE", path, tok, nil, &lim); code != 409 || lim.Error.Code != "device_limit" || len(lim.Devices.Devices) != 5 {
		t.Fatalf("over limit: %d %+v", code, lim)
	}
	// The removal rolled back with the failed claim.
	var held int
	must(t, e.st.Pool.QueryRow(context.Background(), `SELECT count(*) FROM user_devices WHERE user_id = $1 AND premium_at IS NOT NULL`, uid).Scan(&held))
	if held != 5 {
		t.Fatalf("held = %d", held)
	}

	// The device list cannot be read after a removal, or for the limit answer.
	restore := e.failQuery("user_devices", "%SELECT device_id, platform, device_name%")
	defer restore()
	for _, c := range []struct{ method, path string }{
		{"DELETE", "/v1/me/devices/" + store.DeviceHandle(uid, "old-2")},
		{"DELETE", path},
	} {
		if code, _, b := e.raw(c.method, c.path, tok, "", map[string]string{"X-Device-Id": "new"}); code != 500 || errCode(b) != "internal" {
			t.Errorf("%s %s: %d %s", c.method, c.path, code, b)
		}
	}
}

func TestStatsStoreFailure(t *testing.T) {
	e := setup(t)
	const tok = "dev:statfail"
	e.grantPremium(tok, time.Hour)
	e.entitlement(tok, "phone")
	e.exec(`ALTER TABLE word_reviews RENAME TO word_reviews_gone`)
	code, _, b := e.raw("GET", "/v1/me/stats?tz_offset=0", tok, "", map[string]string{"X-Device-Id": "phone"})
	if code != 500 || errCode(b) != "internal" {
		t.Fatalf("stats: %d %s", code, b)
	}
}
