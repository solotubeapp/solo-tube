package httpapi

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/iap"
	"github.com/solotubeapp/solo-tube/backend/internal/iap/iaptest"
)

// ackFailPlay is a Play API whose acknowledgements fail.
type ackFailPlay struct{ *fakePlay }

func (ackFailPlay) Acknowledge(context.Context, string, string) error {
	return errors.New("ack failed")
}

// appStoreServer fakes the App Store Server API's subscription status endpoint.
func appStoreServer(t *testing.T, status func(original string) (int, any)) (*iap.AppStoreAPI, *atomic.Int32) {
	var hits atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		if !strings.HasPrefix(r.Header.Get("Authorization"), "Bearer ") {
			t.Errorf("no bearer token")
		}
		code, body := status(strings.TrimPrefix(r.URL.Path, "/inApps/v1/subscriptions/"))
		w.WriteHeader(code)
		_ = json.NewEncoder(w).Encode(body)
	}))
	t.Cleanup(srv.Close)
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	must(t, err)
	return &iap.AppStoreAPI{KeyID: "K", IssuerID: "I", BundleID: testBundle, Key: key, ProductionURL: srv.URL, SandboxURL: srv.URL}, &hits
}

// With the App Store Server API configured, a purchase is completed with the latest
// transaction and renewal info of its subscription; when Apple cannot be reached the
// signed transaction alone grants its period.
func TestApplePurchaseWithServerAPI(t *testing.T) {
	e := setupIAP(t)
	now := time.Now()
	tx := iaptest.Transaction(testBundle, "9300", "9301", product12, now.Add(-time.Hour), now.Add(24*time.Hour))
	latest := iaptest.Transaction(testBundle, "9300", "9302", product12, now.Add(-time.Hour), now.AddDate(1, 0, 0))
	renewal := map[string]any{"originalTransactionId": "9300", "autoRenewStatus": 0, "productId": product12, "signedDate": now.UnixMilli()}
	api, hits := appStoreServer(t, func(original string) (int, any) {
		if original != "9300" {
			return 404, map[string]any{}
		}
		return 200, map[string]any{"data": []any{map[string]any{"lastTransactions": []any{map[string]any{
			"originalTransactionId": "9300", "status": 1, "signedTransactionInfo": e.chain.Sign(latest), "signedRenewalInfo": e.chain.Sign(renewal)}}}}}
	})
	e.api.IAP.AppStore = api
	var ent entOut
	if code := e.applePurchase("dev:sam", "s-phone", e.chain.Sign(tx), &ent); code != 200 || !ent.Premium {
		t.Fatalf("purchase: %d %+v", code, ent)
	}
	if hits.Load() != 1 || ent.Subscription == nil || ent.Subscription.AutoRenew || ent.Subscription.ExpiresAt.Before(now.AddDate(0, 11, 0)) {
		t.Fatalf("latest state not used: hits %d %+v", hits.Load(), ent.Subscription)
	}
	// Apple down: the device's transaction still grants its period.
	api2, _ := appStoreServer(t, func(string) (int, any) { return 500, map[string]any{} })
	e.api.IAP.AppStore = api2
	tx2 := iaptest.Transaction(testBundle, "9400", "9401", product6, now.Add(-time.Hour), now.Add(24*time.Hour))
	if code := e.applePurchase("dev:tom", "t-phone", e.chain.Sign(tx2), &ent); code != 200 || !ent.Premium {
		t.Fatalf("purchase with Apple down: %d %+v", code, ent)
	}
}

func TestPurchaseRequestValidation(t *testing.T) {
	e := setupIAP(t)
	for _, p := range []string{"/v1/iap/apple", "/v1/iap/google"} {
		if code, _, b := e.raw("POST", p, "dev:val", `{"x":`, nil); code != 400 || errCode(b) != "bad_request" {
			t.Errorf("%s malformed: %d %s", p, code, b)
		}
	}
	for _, tok := range []string{"", strings.Repeat("t", 513)} {
		var out apiError
		if code := e.do("POST", "/v1/iap/google", "dev:val", map[string]string{"product_id": product12, "purchase_token": tok}, &out); code != 400 || out.Error.Code != "invalid_purchase" {
			t.Errorf("token %d chars: %d %+v", len(tok), code, out)
		}
	}
	// A product this server does not sell is not accepted (the app keeps the purchase).
	e.play.set("tok-other", playSub("SUBSCRIPTION_STATE_ACTIVE", "other.product", time.Now().AddDate(0, 1, 0), e.userID("dev:val").String()))
	var out apiError
	if code := e.do("POST", "/v1/iap/google", "dev:val", map[string]string{"product_id": "other.product", "purchase_token": "tok-other"}, &out); code != 422 || out.Error.Code != "purchase_not_accepted" {
		t.Fatalf("unknown product: %d %+v", code, out)
	}
	// An acknowledgement failure does not fail the purchase (the notification acks later).
	e.api.IAP.Play = ackFailPlay{e.play}
	e.play.set("tok-ack", playSub("SUBSCRIPTION_STATE_ACTIVE", product12, time.Now().AddDate(1, 0, 0), e.userID("dev:val").String()))
	var ent entOut
	if code := e.do("POST", "/v1/iap/google", "dev:val", map[string]string{"product_id": product12, "purchase_token": "tok-ack"}, &ent); code != 200 || !ent.Premium {
		t.Fatalf("ack failure: %d %+v", code, ent)
	}
}

func TestAppleNotificationEdgeCases(t *testing.T) {
	e := setupIAP(t)
	if code, _, b := e.raw("POST", "/webhooks/apple", "", `{"x":`, nil); code != 400 || errCode(b) != "bad_request" {
		t.Fatalf("malformed: %d %s", code, b)
	}
	// A notification whose transaction does not verify is acknowledged (a retry cannot fix it).
	n := appleNote("n-bad", "DID_RENEW", "not-a-jws", "")
	if code := e.appleNotify(n); code != 200 {
		t.Fatalf("bad transaction: %d", code)
	}
	// The store failing makes Apple retry.
	now := time.Now()
	tx := iaptest.Transaction(testBundle, "9500", "9501", product12, now.Add(-time.Hour), now.AddDate(1, 0, 0))
	e.exec(`ALTER TABLE subscriptions RENAME TO subscriptions_gone`)
	if code := e.appleNotify(appleNote("n-ok", "DID_RENEW", e.chain.Sign(tx), "")); code != 500 {
		t.Fatalf("store down: %d", code)
	}
}

func TestGoogleNotificationEdgeCases(t *testing.T) {
	e := setupIAP(t)
	auth := "?token=" + rtdnToken
	// No push authentication configured: notifications are refused.
	e.api.Cfg.GoogleRTDNToken = ""
	if code := e.do("POST", "/webhooks/google", "", rtdnBody("m-0", 4, "tok", false), nil); code != 503 {
		t.Fatalf("no auth configured: %d", code)
	}
	e.api.Cfg.GoogleRTDNToken = rtdnToken
	// A test notification (no purchase token) is acknowledged.
	raw := `{"message":{"data":"` + b64(`{"version":"1.0","packageName":"`+testPackage+`","testNotification":{"version":"1.0"}}`) + `","messageId":"t-1"}}`
	if code, _, _ := e.raw("POST", "/webhooks/google"+auth, "", raw, nil); code != 204 {
		t.Fatalf("test notification: %d", code)
	}
	// A product this server does not sell is acknowledged and ignored.
	e.play.set("tok-x", playSub("SUBSCRIPTION_STATE_ACTIVE", "other.product", time.Now().AddDate(0, 1, 0), ""))
	if code := e.do("POST", "/webhooks/google"+auth, "", rtdnBody("m-1", 4, "tok-x", false), nil); code != 204 {
		t.Fatalf("unknown product: %d", code)
	}
	// An acknowledgement failure only logs.
	e.api.IAP.Play = ackFailPlay{e.play}
	e.play.set("tok-y", playSub("SUBSCRIPTION_STATE_ACTIVE", product12, time.Now().AddDate(1, 0, 0), e.userID("dev:gina").String()))
	if code := e.do("POST", "/webhooks/google"+auth, "", rtdnBody("m-2", 4, "tok-y", false), nil); code != 204 {
		t.Fatalf("ack failure: %d", code)
	}
	if ent := e.entitlement("dev:gina", "g"); !ent.Premium {
		t.Fatal("notification not applied")
	}
	// Store failures make Pub/Sub redeliver.
	e.exec(`ALTER TABLE subscriptions RENAME TO subscriptions_gone`)
	if code := e.do("POST", "/webhooks/google"+auth, "", rtdnBody("m-3", 4, "tok-y", false), nil); code != 500 {
		t.Fatalf("save failing: %d", code)
	}
	e.exec(`ALTER TABLE iap_notifications RENAME TO iap_notifications_gone`)
	if code := e.do("POST", "/webhooks/google"+auth, "", rtdnBody("m-4", 4, "tok-y", false), nil); code != 500 {
		t.Fatalf("seen check failing: %d", code)
	}
}

func TestRTDNKind(t *testing.T) {
	for want, n := range map[string]iap.RTDN{
		"test": {TestNotification: &struct {
			Version string `json:"version"`
		}{}},
		"other": {},
	} {
		if got := rtdnKind(n); got != want {
			t.Errorf("rtdnKind = %q, want %q", got, want)
		}
	}
}

func b64(s string) string { return base64.StdEncoding.EncodeToString([]byte(s)) }

// Play reports a product other than the one the app named, and not one this server
// sells: not accepted.
func TestGooglePurchaseProductMismatch(t *testing.T) {
	e := setupIAP(t)
	const tok = "dev:mismatch"
	id := e.userID(tok)
	e.play.set("tok-x", playSub("SUBSCRIPTION_STATE_ACTIVE", "other.product", time.Now().AddDate(0, 1, 0), id.String()))
	var out struct {
		Error struct{ Code string } `json:"error"`
	}
	if code := e.do("POST", "/v1/iap/google", tok, map[string]string{"product_id": product12, "purchase_token": "tok-x"}, &out); code != 422 {
		t.Fatalf("mismatch: %d %+v", code, out)
	}
}

func TestGoogleNotificationTooLarge(t *testing.T) {
	e := setupIAP(t)
	code, _, b := e.raw("POST", "/webhooks/google?token="+rtdnToken, "", `{"message":{"data":"`+strings.Repeat("a", 65<<10)+`"}}`, nil)
	if code != 400 || errCode(b) != "bad_request" {
		t.Fatalf("large body: %d %s", code, b)
	}
}
