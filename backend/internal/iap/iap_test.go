package iap_test

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"io"
	"math/big"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"google.golang.org/api/androidpublisher/v3"
	"google.golang.org/api/option"

	"github.com/solotubeapp/solo-tube/backend/internal/iap"
	"github.com/solotubeapp/solo-tube/backend/internal/iap/iaptest"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

const bundle = "com.solotube.soloTube"

func verifier(c *iaptest.AppleChain) *iap.AppleVerifier {
	return &iap.AppleVerifier{Roots: c.Roots, BundleID: bundle, AllowSandbox: true}
}

func TestAppleRootPinned(t *testing.T) {
	pool := iap.AppleRoots() // panics if the embedded root does not match its fingerprint
	if pool == nil {
		t.Fatal("no pool")
	}
	// A chain from another root is refused by the real verifier.
	c := iaptest.NewAppleChain(true)
	v := &iap.AppleVerifier{Roots: pool, BundleID: bundle}
	now := time.Now()
	if _, err := v.Transaction(c.Sign(iaptest.Transaction(bundle, "1", "1", "p", now, now.Add(time.Hour)))); !errors.Is(err, iap.ErrInvalid) {
		t.Fatalf("foreign chain accepted by Apple root: %v", err)
	}
}

func TestAppleTransactionVerify(t *testing.T) {
	c := iaptest.NewAppleChain(true)
	v := verifier(c)
	now := time.Now()
	jws := c.Sign(iaptest.Transaction(bundle, "1000", "1001", "solotube.premium.12m", now, now.AddDate(1, 0, 0)))
	tx, err := v.Transaction(jws)
	if err != nil {
		t.Fatal(err)
	}
	if tx.OriginalTransactionID != "1000" || tx.ProductID != "solotube.premium.12m" {
		t.Fatalf("decoded %+v", tx)
	}

	// Tampered payload: the signature no longer matches.
	parts := strings.Split(jws, ".")
	evil := iaptest.Transaction(bundle, "1000", "1001", "solotube.premium.12m", now, now.AddDate(10, 0, 0))
	p, _ := json.Marshal(evil)
	if _, err := v.Transaction(parts[0] + "." + base64.RawURLEncoding.EncodeToString(p) + "." + parts[2]); !errors.Is(err, iap.ErrInvalid) {
		t.Fatalf("tampered payload: %v", err)
	}
	// Signed by another chain than the trusted root.
	other := iaptest.NewAppleChain(true)
	if _, err := v.Transaction(other.Sign(evil)); !errors.Is(err, iap.ErrInvalid) {
		t.Fatalf("untrusted root: %v", err)
	}
	// Garbage.
	for _, bad := range []string{"", "a.b", "a.b.c", strings.Repeat("x", 70<<10)} {
		if _, err := v.Transaction(bad); !errors.Is(err, iap.ErrInvalid) {
			t.Fatalf("%q: %v", bad[:min(len(bad), 10)], err)
		}
	}
	// Another app's transaction.
	if _, err := v.Transaction(c.Sign(iaptest.Transaction("com.other.app", "1", "1", "x", now, now))); !errors.Is(err, iap.ErrInvalid) {
		t.Fatalf("other bundle: %v", err)
	}
	// Not a subscription.
	nc := iaptest.Transaction(bundle, "1", "1", "x", now, now)
	nc["type"] = "Consumable"
	if _, err := v.Transaction(c.Sign(nc)); !errors.Is(err, iap.ErrInvalid) {
		t.Fatalf("consumable: %v", err)
	}
	// Sandbox only when allowed.
	sb := iaptest.Transaction(bundle, "2", "2", "solotube.premium.6m", now, now.AddDate(0, 6, 0))
	sb["environment"] = "Sandbox"
	if _, err := v.Transaction(c.Sign(sb)); err != nil {
		t.Fatalf("sandbox refused: %v", err)
	}
	v.AllowSandbox = false
	// Refused as a server setting, not as an invalid purchase (the app keeps it).
	if _, err := v.Transaction(c.Sign(sb)); !errors.Is(err, iap.ErrNotAccepted) || errors.Is(err, iap.ErrInvalid) {
		t.Fatalf("sandbox accepted: %v", err)
	}
	// The certificate chain must be valid at verification time.
	v.Now = func() time.Time { return now.AddDate(2, 0, 0) }
	if _, err := v.Transaction(jws); !errors.Is(err, iap.ErrInvalid) {
		t.Fatalf("expired chain: %v", err)
	}
}

func TestAppleMarkerExtensions(t *testing.T) {
	c := iaptest.NewAppleChain(false) // a valid chain, but not App Store signing certificates
	now := time.Now()
	jws := c.Sign(iaptest.Transaction(bundle, "1", "1", "p", now, now.Add(time.Hour)))
	v := verifier(c)
	if _, err := v.Transaction(jws); !errors.Is(err, iap.ErrInvalid) {
		t.Fatalf("chain without Apple markers accepted: %v", err)
	}
	v.SkipOIDCheck = true
	if _, err := v.Transaction(jws); err != nil {
		t.Fatal(err)
	}
}

func TestAppleNotification(t *testing.T) {
	c := iaptest.NewAppleChain(true)
	v := verifier(c)
	v.AppAppleID = 42
	now := time.Now()
	body := map[string]any{"notificationType": "DID_RENEW", "notificationUUID": "u-1", "signedDate": iaptest.Ms(now),
		"data": map[string]any{"bundleId": bundle, "appAppleId": 42, "environment": "Production",
			"signedTransactionInfo": c.Sign(iaptest.Transaction(bundle, "1", "2", "p", now, now.AddDate(0, 6, 0)))}}
	n, err := v.Notification(c.Sign(body))
	if err != nil || n.NotificationType != "DID_RENEW" || n.Data.SignedTransactionInfo == "" {
		t.Fatalf("notification: %+v %v", n, err)
	}
	body["data"].(map[string]any)["appAppleId"] = 43
	if _, err := v.Notification(c.Sign(body)); !errors.Is(err, iap.ErrInvalid) {
		t.Fatalf("other app id: %v", err)
	}
	delete(body, "notificationUUID")
	if _, err := v.Notification(c.Sign(body)); !errors.Is(err, iap.ErrInvalid) {
		t.Fatalf("no uuid: %v", err)
	}
}

func TestAppleState(t *testing.T) {
	now := time.Now()
	ms := iaptest.Ms
	base := iap.AppleTransaction{OriginalTransactionID: "o", TransactionID: "t", ProductID: "p", PurchaseDate: ms(now.Add(-time.Hour)),
		ExpiresDate: ms(now.Add(24 * time.Hour)), Environment: "Production"}
	cases := []struct {
		name  string
		tx    func(t iap.AppleTransaction) iap.AppleTransaction
		ri    *iap.AppleRenewalInfo
		want  string
		trial bool
		renew bool
		until bool // gives access now
	}{
		{"active", nil, &iap.AppleRenewalInfo{AutoRenewStatus: 1}, store.SubActive, false, true, true},
		{"trial", func(t iap.AppleTransaction) iap.AppleTransaction {
			t.OfferType, t.OfferDiscountType = 1, "FREE_TRIAL"
			return t
		}, nil, store.SubActive, true, true, true},
		{"cancelled but running", nil, &iap.AppleRenewalInfo{AutoRenewStatus: 0}, store.SubActive, false, false, true},
		{"grace", func(t iap.AppleTransaction) iap.AppleTransaction {
			t.ExpiresDate = ms(now.Add(-time.Hour))
			return t
		}, &iap.AppleRenewalInfo{AutoRenewStatus: 1, GracePeriodExpiresDate: ms(now.Add(48 * time.Hour)), IsInBillingRetryPeriod: true}, store.SubGrace, false, true, true},
		{"billing retry", func(t iap.AppleTransaction) iap.AppleTransaction {
			t.ExpiresDate = ms(now.Add(-time.Hour))
			return t
		}, &iap.AppleRenewalInfo{AutoRenewStatus: 1, IsInBillingRetryPeriod: true}, store.SubBillingRetry, false, true, false},
		{"expired", func(t iap.AppleTransaction) iap.AppleTransaction {
			t.ExpiresDate = ms(now.Add(-time.Hour))
			return t
		}, &iap.AppleRenewalInfo{AutoRenewStatus: 1}, store.SubExpired, false, false, false},
		{"refunded", func(t iap.AppleTransaction) iap.AppleTransaction {
			t.RevocationDate = ms(now)
			return t
		}, &iap.AppleRenewalInfo{AutoRenewStatus: 1}, store.SubRevoked, false, false, false},
	}
	for _, c := range cases {
		tx := base
		if c.tx != nil {
			tx = c.tx(base)
		}
		s := iap.AppleState(tx, c.ri, now)
		gives := s.EntitledUntil() != nil && s.EntitledUntil().After(now)
		if s.Status != c.want || s.IsTrial != c.trial || s.AutoRenew != c.renew || gives != c.until {
			t.Errorf("%s: status=%s trial=%v renew=%v access=%v", c.name, s.Status, s.IsTrial, s.AutoRenew, gives)
		}
		if !s.StateAt.Equal(time.UnixMilli(tx.PurchaseDate).UTC()) || s.Platform != "apple" || s.OriginalID != "o" {
			t.Errorf("%s: %+v", c.name, s)
		}
	}
}

func TestAppStoreServerAPI(t *testing.T) {
	key, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	der, _ := x509.MarshalPKCS8PrivateKey(key)
	parsed, err := iap.ParseAppStoreKey(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der}))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := iap.ParseAppStoreKey([]byte("nope")); err == nil {
		t.Fatal("garbage key parsed")
	}
	var gotPath string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotPath = r.URL.Path
		tok := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
		parts := strings.Split(tok, ".")
		if len(parts) != 3 {
			w.WriteHeader(401)
			return
		}
		var h, c map[string]any
		hb, _ := base64.RawURLEncoding.DecodeString(parts[0])
		cb, _ := base64.RawURLEncoding.DecodeString(parts[1])
		_ = json.Unmarshal(hb, &h)
		_ = json.Unmarshal(cb, &c)
		sig, _ := base64.RawURLEncoding.DecodeString(parts[2])
		d := sha256.Sum256([]byte(parts[0] + "." + parts[1]))
		if h["kid"] != "KEY1" || c["iss"] != "issuer" || c["aud"] != "appstoreconnect-v1" || c["bid"] != bundle || len(sig) != 64 ||
			!ecdsa.Verify(&key.PublicKey, d[:], new(big.Int).SetBytes(sig[:32]), new(big.Int).SetBytes(sig[32:])) {
			w.WriteHeader(401)
			return
		}
		if strings.HasSuffix(r.URL.Path, "/missing") {
			w.WriteHeader(404)
			return
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"data": []any{map[string]any{"lastTransactions": []any{
			map[string]any{"originalTransactionId": "other", "status": 2},
			map[string]any{"originalTransactionId": "1000", "status": 1, "signedTransactionInfo": "T", "signedRenewalInfo": "R"},
		}}}})
	}))
	defer srv.Close()
	api := &iap.AppStoreAPI{KeyID: "KEY1", IssuerID: "issuer", BundleID: bundle, Key: parsed, ProductionURL: srv.URL, SandboxURL: srv.URL + "/sb"}
	st, err := api.SubscriptionStatus(context.Background(), "1000", false)
	if err != nil || st.SignedTransactionInfo != "T" || st.SignedRenewalInfo != "R" || gotPath != "/inApps/v1/subscriptions/1000" {
		t.Fatalf("status %+v %v %s", st, err, gotPath)
	}
	if _, err := api.SubscriptionStatus(context.Background(), "1000", true); err != nil || gotPath != "/sb/inApps/v1/subscriptions/1000" {
		t.Fatalf("sandbox host: %v %s", err, gotPath)
	}
	if _, err := api.SubscriptionStatus(context.Background(), "missing", false); !errors.Is(err, iap.ErrNotFound) {
		t.Fatalf("missing: %v", err)
	}
}

func TestGoogleState(t *testing.T) {
	now := time.Now()
	future, past := now.Add(30*24*time.Hour).Format(time.RFC3339Nano), now.Add(-time.Hour).Format(time.RFC3339Nano)
	sp := func(state, expiry string, renew, trial bool) *androidpublisher.SubscriptionPurchaseV2 {
		li := &androidpublisher.SubscriptionPurchaseLineItem{ProductId: "solotube.premium.6m", ExpiryTime: expiry,
			AutoRenewingPlan: &androidpublisher.AutoRenewingPlan{AutoRenewEnabled: renew}}
		if trial {
			li.OfferPhase = &androidpublisher.OfferPhase{FreeTrial: &androidpublisher.FreeTrialOfferPhase{}}
		}
		return &androidpublisher.SubscriptionPurchaseV2{SubscriptionState: state, LineItems: []*androidpublisher.SubscriptionPurchaseLineItem{li}}
	}
	cases := []struct {
		name   string
		in     *androidpublisher.SubscriptionPurchaseV2
		status string
		access bool
		renew  bool
	}{
		{"active", sp("SUBSCRIPTION_STATE_ACTIVE", future, true, false), store.SubActive, true, true},
		{"canceled", sp("SUBSCRIPTION_STATE_CANCELED", future, false, false), store.SubActive, true, false},
		{"canceled past", sp("SUBSCRIPTION_STATE_CANCELED", past, false, false), store.SubExpired, false, false},
		{"grace", sp("SUBSCRIPTION_STATE_IN_GRACE_PERIOD", future, true, false), store.SubGrace, true, true},
		{"grace past expiry", sp("SUBSCRIPTION_STATE_IN_GRACE_PERIOD", past, true, false), store.SubGrace, true, true},
		{"on hold", sp("SUBSCRIPTION_STATE_ON_HOLD", past, true, false), store.SubOnHold, false, false},
		{"paused", sp("SUBSCRIPTION_STATE_PAUSED", future, true, false), store.SubPaused, false, false},
		{"pending", sp("SUBSCRIPTION_STATE_PENDING", future, true, false), store.SubPending, false, false},
		{"expired", sp("SUBSCRIPTION_STATE_EXPIRED", past, false, false), store.SubExpired, false, false},
	}
	for _, c := range cases {
		s := iap.GoogleState(c.in, "tok", now)
		gives := s.EntitledUntil() != nil && s.EntitledUntil().After(now)
		if s.Status != c.status || gives != c.access || s.AutoRenew != c.renew || s.ProductID != "solotube.premium.6m" {
			t.Errorf("%s: %+v access=%v", c.name, s, gives)
		}
	}
	trial := iap.GoogleState(sp("SUBSCRIPTION_STATE_ACTIVE", future, true, true), "tok", now)
	if !trial.IsTrial {
		t.Fatal("free trial not detected")
	}
	up := sp("SUBSCRIPTION_STATE_ACTIVE", future, true, false)
	up.LinkedPurchaseToken = "old"
	up.TestPurchase = &androidpublisher.TestPurchase{}
	if s := iap.GoogleState(up, "new", now); s.LinkedID != "old" || s.Environment != "sandbox" {
		t.Fatalf("linked/test: %+v", s)
	}
}

func TestDecodeRTDN(t *testing.T) {
	data := base64.StdEncoding.EncodeToString([]byte(`{"version":"1.0","packageName":"com.x","eventTimeMillis":"1",
		"subscriptionNotification":{"version":"1.0","notificationType":4,"purchaseToken":"tok","subscriptionId":"p"}}`))
	n, id, err := iap.DecodeRTDN([]byte(`{"message":{"data":"` + data + `","messageId":"m1"},"subscription":"s"}`))
	if err != nil || id != "m1" || n.SubscriptionNotification.PurchaseToken != "tok" || n.PackageName != "com.x" {
		t.Fatalf("%+v %s %v", n, id, err)
	}
	for _, bad := range []string{`{}`, `nope`, `{"message":{"data":"***","messageId":"m"}}`} {
		if _, _, err := iap.DecodeRTDN([]byte(bad)); !errors.Is(err, iap.ErrInvalid) {
			t.Fatalf("%s: %v", bad, err)
		}
	}
}

func TestPlayAPI(t *testing.T) {
	var acked string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.Method == "GET" && strings.HasSuffix(r.URL.Path, "/purchases/subscriptionsv2/tokens/good"):
			_ = json.NewEncoder(w).Encode(map[string]any{"subscriptionState": "SUBSCRIPTION_STATE_ACTIVE", "acknowledgementState": "ACKNOWLEDGEMENT_STATE_PENDING",
				"externalAccountIdentifiers": map[string]string{"obfuscatedExternalAccountId": "acct"},
				"lineItems":                  []any{map[string]any{"productId": "solotube.premium.12m", "expiryTime": "2030-01-01T00:00:00Z"}}})
		case r.Method == "GET":
			w.WriteHeader(404)
			_, _ = w.Write([]byte(`{"error":{"code":404,"message":"not found"}}`))
		case r.Method == "POST" && strings.HasSuffix(r.URL.Path, ":acknowledge"):
			acked = r.URL.Path
			_, _ = w.Write([]byte(`{}`))
		}
	}))
	defer srv.Close()
	ctx := context.Background()
	p, err := iap.NewPlayAPI(ctx, "com.solotube.solo_tube", option.WithEndpoint(srv.URL), option.WithoutAuthentication())
	if err != nil {
		t.Fatal(err)
	}
	sp, err := p.Subscription(ctx, "good")
	if err != nil || iap.GoogleProduct(sp) != "solotube.premium.12m" || iap.GoogleAccount(sp) != "acct" || !iap.NeedsAcknowledge(sp) {
		t.Fatalf("%+v %v", sp, err)
	}
	if _, err := p.Subscription(ctx, "bad"); !errors.Is(err, iap.ErrNotFound) {
		t.Fatalf("unknown token: %v", err)
	}
	if err := p.Acknowledge(ctx, "solotube.premium.12m", "good"); err != nil || !strings.Contains(acked, "/subscriptions/solotube.premium.12m/tokens/good:acknowledge") {
		t.Fatalf("ack %v %s", err, acked)
	}
}

func TestPushVerifier(t *testing.T) {
	g := iaptest.NewGoogle()
	defer g.Close()
	v := &iap.PushVerifier{Audience: "https://api.example/webhooks/google", Email: "rtdn@proj.iam.gserviceaccount.com", CertsURL: g.Certs.URL}
	ctx := context.Background()
	good := iaptest.PushClaims(v.Audience, v.Email)
	if err := v.Verify(ctx, g.Token(good)); err != nil {
		t.Fatal(err)
	}
	if err := v.Verify(ctx, g.Token(good)); err != nil || g.Fetches != 1 {
		t.Fatalf("keys not cached: %v fetches=%d", err, g.Fetches)
	}
	mut := func(k string, val any) map[string]any {
		c := iaptest.PushClaims(v.Audience, v.Email)
		c[k] = val
		return c
	}
	for name, claims := range map[string]map[string]any{
		"audience": mut("aud", "https://evil"),
		"issuer":   mut("iss", "https://evil"),
		"expired":  mut("exp", time.Now().Add(-time.Hour).Unix()),
		"future":   mut("iat", time.Now().Add(time.Hour).Unix()),
		"email":    mut("email", "someone@else.com"),
		"verified": mut("email_verified", false),
	} {
		if err := v.Verify(ctx, g.Token(claims)); !errors.Is(err, iap.ErrPushAuth) {
			t.Errorf("%s accepted: %v", name, err)
		}
	}
	tok := g.Token(good)
	if err := v.Verify(ctx, tok[:len(tok)-4]+"AAAA"); !errors.Is(err, iap.ErrPushAuth) {
		t.Fatalf("bad signature: %v", err)
	}
	other := iaptest.NewGoogle()
	defer other.Close()
	other.KID = "other-kid"
	if err := v.Verify(ctx, other.Token(good)); !errors.Is(err, iap.ErrPushAuth) {
		t.Fatalf("unknown key: %v", err)
	}
	if err := v.Verify(ctx, "not-a-jwt"); !errors.Is(err, iap.ErrPushAuth) {
		t.Fatalf("garbage: %v", err)
	}
}

// Review #5: without a configured service account email any Google account could mint
// a token for the audience, so the verifier refuses to work without one.
func TestPushVerifierNeedsEmail(t *testing.T) {
	g := iaptest.NewGoogle()
	defer g.Close()
	v := &iap.PushVerifier{Audience: "https://api.example/webhooks/google", CertsURL: g.Certs.URL}
	if err := v.Verify(context.Background(), g.Token(iaptest.PushClaims(v.Audience, "attacker@evil.iam.gserviceaccount.com"))); !errors.Is(err, iap.ErrPushAuth) {
		t.Fatalf("any service account accepted: %v", err)
	}
}

// Review #20: a slow key-set fetch (unknown kid) must not hold up pushes signed with a
// key already cached.
func TestPushVerifierFetchDoesNotBlockCachedKeys(t *testing.T) {
	g := iaptest.NewGoogle()
	defer g.Close()
	slow := make(chan struct{})
	var calls atomic.Int32
	certs := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if calls.Add(1) > 1 {
			<-slow // Google's certs endpoint hangs
		}
		resp, err := http.Get(g.Certs.URL)
		if err != nil {
			w.WriteHeader(502)
			return
		}
		defer resp.Body.Close()
		_, _ = io.Copy(w, resp.Body)
	}))
	defer certs.Close()
	defer close(slow)
	const email = "rtdn@proj.iam.gserviceaccount.com"
	v := &iap.PushVerifier{Audience: "https://api.example/webhooks/google", Email: email, CertsURL: certs.URL}
	ctx := context.Background()
	good := g.Token(iaptest.PushClaims(v.Audience, email))
	if err := v.Verify(ctx, good); err != nil {
		t.Fatal(err)
	}
	// Unknown kid after a minute: a refetch starts and hangs.
	iap.AgeKeysForTest(v, 2*time.Minute)
	other := iaptest.NewGoogle()
	defer other.Close()
	other.KID = "new-kid"
	go func() { _ = v.Verify(ctx, other.Token(iaptest.PushClaims(v.Audience, email))) }()
	for calls.Load() < 2 {
		time.Sleep(time.Millisecond)
	}
	done := make(chan error, 1)
	go func() { done <- v.Verify(ctx, good) }()
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("a cached key waited for the key-set fetch")
	}
}
