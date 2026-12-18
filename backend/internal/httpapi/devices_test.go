package httpapi

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"slices"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// doKey sends a request from device (X-Device-Id) holding key (X-Device-Key, "" sends none).
func (e *env) doKey(device, key, method, path, token string, body, out any) int {
	e.t.Helper()
	var rd io.Reader
	if body != nil {
		b, _ := json.Marshal(body)
		rd = bytes.NewReader(b)
	}
	req, _ := http.NewRequest(method, e.srv.URL+path, rd)
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", "application/json")
	if device != "" {
		req.Header.Set("X-Device-Id", device)
	}
	if key != "" {
		req.Header.Set("X-Device-Key", key)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		e.t.Fatal(err)
	}
	defer resp.Body.Close()
	raw, _ := io.ReadAll(resp.Body)
	if out != nil && len(raw) > 0 {
		if err := json.Unmarshal(raw, out); err != nil {
			e.t.Fatalf("%s %s: decode %q: %v", method, path, raw, err)
		}
	}
	return resp.StatusCode
}

type devicesBody struct {
	Devices []struct {
		ID         string `json:"id"`
		ThisDevice bool   `json:"this_device"`
	} `json:"devices"`
	Device string `json:"device"`
}

// Review #6: taking a device's Premium slot (by the learner or the 60-day sweep) must
// not stop its push notifications, and a push-token refresh must not undo the removal.
func TestDeviceRemovalKeepsPush(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	const tok = "dev:pia"
	id := e.grantPremium(tok, 30*24*time.Hour)
	for _, d := range []string{"phone", "tablet", "web"} {
		e.entitlement(tok, d)
	}
	pushTok := func(device, token string) {
		t.Helper()
		if code := e.doFrom(device, "PUT", "/v1/me/push-token", tok, map[string]any{"token": token, "platform": "android"}, nil); code != 204 && code != 200 {
			t.Fatalf("push token %s: %d", device, code)
		}
	}
	pushTok("web", "push-token-web-0123456789")
	pushTok("phone", "push-token-phone-0123456789")
	tokens := func() []string {
		t.Helper()
		pc, err := e.st.LoadPushContext(ctx, id)
		must(t, err)
		return pc.Tokens
	}

	if code := e.doFrom("tablet", "DELETE", "/v1/me/devices/"+store.DeviceHandle(id, "web"), tok, nil, nil); code != 200 {
		t.Fatalf("remove web: %d", code)
	}
	if got := tokens(); !slices.Contains(got, "push-token-web-0123456789") {
		t.Fatalf("removed device lost its push: %v", got)
	}
	// FCM rotates the token: the device stays removed (no automatic slot back).
	pushTok("web", "push-token-web-rotated-0123")
	if code := e.doFrom("tablet", "DELETE", "/v1/me/devices/"+store.DeviceHandle(id, "phone"), tok, nil, nil); code != 200 {
		t.Fatalf("remove phone: %d", code)
	}
	if ent := e.entitlement(tok, "web"); ent.Premium || ent.Device != store.DeviceRemoved {
		t.Fatalf("push refresh resurrected the slot: %+v", ent)
	}

	// The 60-day sweep frees the slot but keeps the notifications.
	e.entitlement(tok, "phone2")
	_, err := e.st.Pool.Exec(ctx, `UPDATE user_devices SET last_seen_at = now() - interval '61 days', push_token = 'push-token-tablet-0123456789'
		WHERE user_id = $1 AND device_id = 'tablet'`, id)
	must(t, err)
	n, err := e.st.ExpireInactiveDevices(ctx, time.Now().Add(-store.DeviceInactiveAfter), 100)
	if err != nil || n != 1 {
		t.Fatalf("sweep: %d %v", n, err)
	}
	if got := tokens(); !slices.Contains(got, "push-token-tablet-0123456789") || !slices.Contains(got, "push-token-web-rotated-0123") {
		t.Fatalf("sweep stopped push: %v", got)
	}
}

// Review #7: clients never see raw device ids, and a copied id without its install key
// does not carry the slot.
func TestDeviceHandlesAndKeys(t *testing.T) {
	e := setup(t)
	const tok = "dev:kim"
	id := e.grantPremium(tok, 30*24*time.Hour)
	for _, d := range []string{"phone", "tablet", "web"} {
		var ent entOut
		if code := e.doKey(d, "key-"+d+"-0123456789abcdef", "GET", "/v1/me/entitlement", tok, nil, &ent); code != 200 || !ent.Premium {
			t.Fatalf("%s: %d %+v", d, code, ent)
		}
	}
	var devs devicesBody
	if code := e.doKey("phone", "key-phone-0123456789abcdef", "GET", "/v1/me/devices", tok, nil, &devs); code != 200 || len(devs.Devices) != 3 {
		t.Fatalf("devices: %d %+v", code, devs)
	}
	this := 0
	for _, d := range devs.Devices {
		if d.ID == "phone" || d.ID == "tablet" || d.ID == "web" {
			t.Fatalf("raw device id returned: %+v", devs)
		}
		if d.ThisDevice {
			this++
			if d.ID != store.DeviceHandle(id, "phone") {
				t.Fatalf("this device handle: %+v", d)
			}
		}
	}
	if this != 1 {
		t.Fatalf("this_device flags: %+v", devs)
	}
	// A raw id is not a handle.
	if code := e.doKey("phone", "key-phone-0123456789abcdef", "DELETE", "/v1/me/devices/web", tok, nil, nil); code != 404 {
		t.Fatalf("delete by raw id: %d", code)
	}

	// The id of a slot holder copied into another client, with another key or none.
	for _, key := range []string{"some-other-key-0123456789", ""} {
		var ent entOut
		if code := e.doKey("web", key, "GET", "/v1/me/entitlement", tok, nil, &ent); code != 200 || ent.Premium {
			t.Fatalf("copied id with key %q: %d %+v", key, code, ent)
		}
	}
	// The real install still has it.
	var ent entOut
	if code := e.doKey("web", "key-web-0123456789abcdef", "GET", "/v1/me/entitlement", tok, nil, &ent); code != 200 || !ent.Premium {
		t.Fatalf("real install: %d %+v", code, ent)
	}
	// Removing by handle works.
	if code := e.doKey("phone", "key-phone-0123456789abcdef", "DELETE", "/v1/me/devices/"+store.DeviceHandle(id, "web"), tok, nil, &devs); code != 200 || len(devs.Devices) != 2 {
		t.Fatalf("delete by handle: %d %+v", code, devs)
	}
}

// Review #7: random device ids cannot grow an account's device rows without bound.
func TestDeviceRowsCapped(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	const tok = "dev:max"
	id := e.grantPremium(tok, 30*24*time.Hour)
	for _, d := range []string{"a", "b", "c"} {
		e.entitlement(tok, d)
	}
	for i := range store.MaxDeviceRows + 15 {
		e.doFrom(fmt.Sprintf("rand-%03d", i), "GET", "/v1/me", tok, nil, nil)
	}
	var rows, slots int
	must(t, e.st.Pool.QueryRow(ctx, `SELECT count(*), count(*) FILTER (WHERE premium_at IS NOT NULL) FROM user_devices WHERE user_id = $1`, id).Scan(&rows, &slots))
	if rows > store.MaxDeviceRows || slots != 3 {
		t.Fatalf("rows %d (max %d), slots %d", rows, store.MaxDeviceRows, slots)
	}
}

// Review #10: a device in the "limit" state must not take the account's row lock on
// every request.
func TestLimitDeviceTakesNoLock(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	const tok = "dev:lou"
	id := e.grantPremium(tok, 30*24*time.Hour)
	for _, d := range []string{"a", "b", "c"} {
		e.entitlement(tok, d)
	}
	e.entitlement(tok, "d")
	tx, err := e.st.Pool.Begin(ctx)
	must(t, err)
	defer tx.Rollback(ctx) //nolint:errcheck
	_, err = tx.Exec(ctx, `SELECT 1 FROM users WHERE id = $1 FOR UPDATE`, id)
	must(t, err)
	cctx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	a, err := e.st.DeviceAccess(cctx, id, "d", time.Now())
	if err != nil || a.Device != store.DeviceLimit {
		t.Fatalf("limit device blocked on the account lock: %+v %v", a, err)
	}
}
