package iap_test

import (
	"context"
	"crypto"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"math/big"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"google.golang.org/api/androidpublisher/v3"
	"google.golang.org/api/option"

	"github.com/solotubeapp/solo-tube/backend/internal/iap"
	"github.com/solotubeapp/solo-tube/backend/internal/iap/iaptest"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

type roundTrip func(*http.Request) (*http.Response, error)

func (f roundTrip) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func b64(v any) string {
	b, _ := json.Marshal(v)
	return base64.RawURLEncoding.EncodeToString(b)
}

func TestVerifyJWSMalformed(t *testing.T) {
	c := iaptest.NewAppleChain(true)
	v := verifier(c)
	x5c := c.X5c()
	good := c.Sign(map[string]any{"a": 1})
	parts := strings.Split(good, ".")
	cases := map[string]string{
		"header JSON":         base64.RawURLEncoding.EncodeToString([]byte("nope")) + ".e30.sig",
		"alg":                 b64(map[string]any{"alg": "RS256", "x5c": x5c}) + ".e30.sig",
		"short chain":         b64(map[string]any{"alg": "ES256", "x5c": x5c[:1]}) + ".e30.sig",
		"certificate base64":  b64(map[string]any{"alg": "ES256", "x5c": []string{"%%%", x5c[1]}}) + ".e30.sig",
		"certificate DER":     b64(map[string]any{"alg": "ES256", "x5c": []string{base64.StdEncoding.EncodeToString([]byte("junk")), x5c[1]}}) + ".e30.sig",
		"signature base64":    parts[0] + "." + parts[1] + ".!!!",
		"signature length":    parts[0] + "." + parts[1] + "." + base64.RawURLEncoding.EncodeToString([]byte("short")),
		"payload base64":      c.SignSegment("!!!"),
		"transaction payload": c.Sign("a string"),
	}
	for name, jws := range cases {
		if _, err := v.Transaction(jws); !errors.Is(err, iap.ErrInvalid) {
			t.Errorf("%s: %v", name, err)
		}
	}
	if _, err := v.Transaction(c.Sign(map[string]any{"bundleId": bundle, "type": "Auto-Renewable Subscription"})); err == nil ||
		!strings.Contains(err.Error(), "without ids") {
		t.Errorf("no ids: %v", err)
	}
	if _, err := v.RenewalInfo("x.y"); !errors.Is(err, iap.ErrInvalid) {
		t.Errorf("renewal jws: %v", err)
	}
	if _, err := v.RenewalInfo(c.Sign(7)); err == nil || !strings.Contains(err.Error(), "renewal info payload") {
		t.Errorf("renewal payload: %v", err)
	}
	if ri, err := v.RenewalInfo(c.Sign(map[string]any{"autoRenewStatus": 1})); err != nil || ri.AutoRenewStatus != 1 {
		t.Errorf("renewal: %+v %v", ri, err)
	}
	if _, err := v.Notification(c.Sign([]int{1})); err == nil || !strings.Contains(err.Error(), "notification payload") {
		t.Errorf("notification payload: %v", err)
	}
	if _, err := v.Notification(c.Sign(map[string]any{"notificationUUID": "u", "data": map[string]any{"bundleId": "com.other"}})); err == nil ||
		!strings.Contains(err.Error(), "another app") {
		t.Errorf("other bundle: %v", err)
	}
}

// A chain whose leaf holds an RSA key cannot have signed an ES256 JWS.
func TestVerifyJWSRSALeaf(t *testing.T) {
	now := time.Now()
	caKey, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	ca := &x509.Certificate{SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: "root"}, NotBefore: now.Add(-time.Hour),
		NotAfter: now.Add(time.Hour), IsCA: true, BasicConstraintsValid: true, KeyUsage: x509.KeyUsageCertSign}
	caDER, _ := x509.CreateCertificate(rand.Reader, ca, ca, &caKey.PublicKey, caKey)
	caCert, _ := x509.ParseCertificate(caDER)
	leafKey, _ := rsa.GenerateKey(rand.Reader, 2048)
	leafDER, _ := x509.CreateCertificate(rand.Reader, &x509.Certificate{SerialNumber: big.NewInt(2), Subject: pkix.Name{CommonName: "leaf"},
		NotBefore: now.Add(-time.Hour), NotAfter: now.Add(time.Hour)}, caCert, &leafKey.PublicKey, caKey)
	roots := x509.NewCertPool()
	roots.AddCert(caCert)
	v := &iap.AppleVerifier{Roots: roots, BundleID: bundle, SkipOIDCheck: true}
	enc := base64.StdEncoding.EncodeToString
	jws := b64(map[string]any{"alg": "ES256", "x5c": []string{enc(leafDER), enc(caDER)}}) + ".e30." + strings.Repeat("A", 86)
	if _, err := v.VerifyJWS(jws); err == nil || !strings.Contains(err.Error(), "not ECDSA") {
		t.Fatal(err)
	}
}

func TestAppleStateSignedAndEnvironment(t *testing.T) {
	now := time.Now()
	tx := iap.AppleTransaction{OriginalTransactionID: "o", ProductID: "p", PurchaseDate: iaptest.Ms(now), ExpiresDate: iaptest.Ms(now.Add(time.Hour)), SignedDate: 1000}
	s := iap.AppleState(tx, &iap.AppleRenewalInfo{SignedDate: 5000}, now)
	if s.Environment != "production" || !s.SignedAt.Equal(time.UnixMilli(5000).UTC()) {
		t.Fatalf("%+v", s)
	}
}

func TestAppStoreAPIFailures(t *testing.T) {
	ctx := context.Background()
	key, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	rsaKey, _ := rsa.GenerateKey(rand.Reader, 2048)
	der, _ := x509.MarshalPKCS8PrivateKey(rsaKey)
	if _, err := iap.ParseAppStoreKey(pemBlock(der)); err == nil || !strings.Contains(err.Error(), "not an EC key") {
		t.Fatalf("rsa key: %v", err)
	}
	if _, err := iap.ParseAppStoreKey(pemBlock([]byte("junk"))); err == nil || !strings.Contains(err.Error(), "App Store key:") {
		t.Fatalf("junk key: %v", err)
	}
	// The default hosts (no request leaves the process).
	var hosts []string
	api := &iap.AppStoreAPI{KeyID: "K", IssuerID: "i", BundleID: bundle, Key: key, HTTP: &http.Client{Transport: roundTrip(func(r *http.Request) (*http.Response, error) {
		hosts = append(hosts, r.URL.Host)
		body := `{"data":[{"lastTransactions":[{"originalTransactionId":"other"}]}]}`
		if r.URL.Host == "api.storekit-sandbox.itunes.apple.com" {
			body = "not json"
		}
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(body)), Header: http.Header{}}, nil
	})}}
	if _, err := api.SubscriptionStatus(ctx, "1", false); !errors.Is(err, iap.ErrNotFound) {
		t.Fatalf("not in the list: %v", err)
	}
	if _, err := api.SubscriptionStatus(ctx, "1", true); err == nil || !strings.Contains(err.Error(), "response") {
		t.Fatalf("bad body: %v", err)
	}
	if strings.Join(hosts, ",") != "api.storekit.itunes.apple.com,api.storekit-sandbox.itunes.apple.com" {
		t.Fatalf("hosts %v", hosts)
	}
	api.HTTP = &http.Client{Transport: roundTrip(func(*http.Request) (*http.Response, error) {
		return &http.Response{StatusCode: 500, Body: io.NopCloser(strings.NewReader("boom")), Header: http.Header{}}, nil
	})}
	if _, err := api.SubscriptionStatus(ctx, "1", false); err == nil || !strings.Contains(err.Error(), "status 500: boom") {
		t.Fatalf("5xx: %v", err)
	}
	api.HTTP = &http.Client{Transport: roundTrip(func(*http.Request) (*http.Response, error) { return nil, errors.New("dial refused") })}
	if _, err := api.SubscriptionStatus(ctx, "1", false); err == nil || !strings.Contains(err.Error(), "dial refused") {
		t.Fatalf("transport: %v", err)
	}
	api.ProductionURL = "http://\x7f"
	if _, err := api.SubscriptionStatus(ctx, "1", false); err == nil {
		t.Fatal("bad URL accepted")
	}
	// A key that cannot sign (no private scalar) fails before any request.
	bad := &iap.AppStoreAPI{Key: &ecdsa.PrivateKey{PublicKey: key.PublicKey, D: big.NewInt(0)}}
	if _, err := bad.SubscriptionStatus(ctx, "1", false); err == nil {
		t.Fatal("unusable key signed a token")
	}
	// Without a client of its own it uses a default one (here against a test server).
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(404) }))
	defer srv.Close()
	def := &iap.AppStoreAPI{Key: key, ProductionURL: srv.URL}
	if _, err := def.SubscriptionStatus(ctx, "1", false); !errors.Is(err, iap.ErrNotFound) {
		t.Fatal(err)
	}
}

func pemBlock(der []byte) []byte {
	return []byte("-----BEGIN PRIVATE KEY-----\n" + base64.StdEncoding.EncodeToString(der) + "\n-----END PRIVATE KEY-----\n")
}

func TestGoogleEdges(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(400)
		_, _ = w.Write([]byte(`{"error":{"code":400,"message":"bad token"}}`))
	}))
	defer srv.Close()
	ctx := context.Background()
	p, err := iap.NewPlayAPI(ctx, "pkg", option.WithEndpoint(srv.URL), option.WithoutAuthentication())
	if err != nil {
		t.Fatal(err)
	}
	if _, err := p.Subscription(ctx, "t"); !errors.Is(err, iap.ErrInvalid) || !strings.Contains(err.Error(), "bad token") {
		t.Fatalf("400: %v", err)
	}
	sp := &androidpublisher.SubscriptionPurchaseV2{SubscriptionState: "SUBSCRIPTION_STATE_ACTIVE",
		LineItems: []*androidpublisher.SubscriptionPurchaseLineItem{{ProductId: "p1", ExpiryTime: "not a time"}}}
	if iap.GoogleAccount(sp) != "" {
		t.Fatal("account")
	}
	s := iap.GoogleState(sp, "tok", time.Now())
	if s.ProductID != "p1" || s.ExpiresAt != nil || s.Status != store.SubExpired {
		t.Fatalf("%+v", s)
	}
	if iap.GoogleProduct(&androidpublisher.SubscriptionPurchaseV2{}) != "" {
		t.Fatal("product")
	}
	body, _ := json.Marshal(map[string]any{"message": map[string]any{"messageId": "m", "data": base64.StdEncoding.EncodeToString([]byte("nope"))}})
	if _, _, err := iap.DecodeRTDN(body); !errors.Is(err, iap.ErrInvalid) {
		t.Fatal(err)
	}
}

func signRS256(key *rsa.PrivateKey, header, claims string) string {
	d := sha256.Sum256([]byte(header + "." + claims))
	sig, _ := rsa.SignPKCS1v15(rand.Reader, key, crypto.SHA256, d[:])
	return header + "." + claims + "." + base64.RawURLEncoding.EncodeToString(sig)
}

func TestPushVerifierMalformed(t *testing.T) {
	g := iaptest.NewGoogle()
	defer g.Close()
	ctx := context.Background()
	v := &iap.PushVerifier{Audience: "aud", Email: "e@x", CertsURL: g.Certs.URL}
	hdr := b64(map[string]string{"alg": "RS256", "kid": g.KID})
	for name, tok := range map[string]string{
		"header base64": "!!!.e30.sig",
		"header alg":    b64(map[string]string{"alg": "none"}) + ".e30.sig",
		"signature":     hdr + ".e30.!!!",
		"claims":        signRS256(g.Key, hdr, base64.RawURLEncoding.EncodeToString([]byte("nope"))),
	} {
		if err := v.Verify(ctx, tok); !errors.Is(err, iap.ErrPushAuth) {
			t.Errorf("%s: %v", name, err)
		}
	}
}

func TestPushVerifierKeyFetchFailures(t *testing.T) {
	ctx := context.Background()
	g := iaptest.NewGoogle()
	defer g.Close()
	tok := g.Token(iaptest.PushClaims("aud", "e@x"))
	serve := func(status int, body string) *http.Client {
		return &http.Client{Transport: roundTrip(func(r *http.Request) (*http.Response, error) {
			if r.URL.String() != iap.GoogleCertsURL {
				t.Errorf("certs URL %s", r.URL)
			}
			return &http.Response{StatusCode: status, Body: io.NopCloser(strings.NewReader(body)), Header: http.Header{}}, nil
		})}
	}
	for name, hc := range map[string]*http.Client{
		"status": serve(503, ""),
		"body":   serve(200, "not json"),
		"transport": {Transport: roundTrip(func(*http.Request) (*http.Response, error) {
			return nil, errors.New("dial refused")
		})},
	} {
		v := &iap.PushVerifier{Audience: "aud", Email: "e@x", HTTP: hc}
		if err := v.Verify(ctx, tok); err == nil || !strings.Contains(err.Error(), "google certs") {
			t.Errorf("%s: %v", name, err)
		}
	}
	v := &iap.PushVerifier{Audience: "aud", Email: "e@x", CertsURL: "http://\x7f"}
	if err := v.Verify(ctx, tok); err == nil {
		t.Error("bad certs URL accepted")
	}
	// Keys that are not RSA or not decodable are skipped: the token's key stays unknown.
	set, _ := json.Marshal(map[string]any{"keys": []map[string]string{
		{"kid": g.KID, "kty": "EC", "n": "AQAB", "e": "AQAB"},
		{"kid": g.KID, "kty": "RSA", "n": "!!", "e": "AQAB"},
		{"kid": g.KID, "kty": "RSA", "n": "AQAB", "e": base64.RawURLEncoding.EncodeToString([]byte{1, 2, 3, 4, 5})},
	}})
	v = &iap.PushVerifier{Audience: "aud", Email: "e@x", HTTP: serve(200, string(set))}
	if err := v.Verify(ctx, tok); err == nil || !strings.Contains(err.Error(), "unknown key") {
		t.Errorf("skipped keys: %v", err)
	}
	// Default clock and client against the fake key set.
	v = &iap.PushVerifier{Audience: "aud", Email: "e@x", CertsURL: g.Certs.URL}
	if err := v.Verify(ctx, tok); err != nil {
		t.Fatal(err)
	}
}

func TestSmallIAPEdges(t *testing.T) {
	c := iaptest.NewAppleChain(true)
	if _, err := verifier(c).Notification("not.a.jws"); !errors.Is(err, iap.ErrInvalid) {
		t.Fatal(err)
	}
	if _, err := iap.NewPlayAPI(context.Background(), "pkg", option.WithoutAuthentication(), option.WithAPIKey("k")); err == nil {
		t.Fatal("conflicting options accepted")
	}
	now := time.Now()
	sp := &androidpublisher.SubscriptionPurchaseV2{SubscriptionState: "SUBSCRIPTION_STATE_ACTIVE", LineItems: []*androidpublisher.SubscriptionPurchaseLineItem{
		{ProductId: "p", ExpiryTime: now.Add(time.Hour).Format(time.RFC3339Nano), LatestSuccessfulOrderId: "GPA.1"}}}
	if s := iap.GoogleState(sp, "tok", now); s.LatestTxnID != "GPA.1" || s.Status != store.SubActive {
		t.Fatalf("%+v", s)
	}
	// The verifier's clock decides expiry.
	g := iaptest.NewGoogle()
	defer g.Close()
	v := &iap.PushVerifier{Audience: "aud", Email: "e@x", CertsURL: g.Certs.URL, Now: func() time.Time { return now.Add(3 * time.Hour) }}
	if err := v.Verify(context.Background(), g.Token(iaptest.PushClaims("aud", "e@x"))); err == nil || !strings.Contains(err.Error(), "expired") {
		t.Fatal(err)
	}
}
