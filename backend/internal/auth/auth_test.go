package auth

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
	"math/big"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestLockDurationGrows(t *testing.T) {
	for _, c := range []struct {
		fails int64
		want  time.Duration
	}{
		{1, 0}, {7, 0}, {8, 15 * time.Minute}, {9, 0}, {11, 0}, {12, time.Hour}, {16, 4 * time.Hour},
		{20, 16 * time.Hour}, {24, 24 * time.Hour}, {28, 24 * time.Hour}, {29, 0},
	} {
		if got := lockDuration(c.fails, otpEmailLockAt, otpEmailLockEvery); got != c.want {
			t.Errorf("lockDuration(%d) = %v, want %v", c.fails, got, c.want)
		}
	}
	if got := lockDuration(30, otpIPLockAt, otpIPLockEvery); got != 15*time.Minute {
		t.Errorf("ip lock at 30 = %v", got)
	}
	if got := lockDuration(40, otpIPLockAt, otpIPLockEvery); got != time.Hour {
		t.Errorf("ip lock at 40 = %v", got)
	}
}

func appleKey(t *testing.T) (*ecdsa.PrivateKey, []byte) {
	k, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	der, err := x509.MarshalPKCS8PrivateKey(k)
	if err != nil {
		t.Fatal(err)
	}
	return k, pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der})
}

// fakeApple plays appleid.apple.com: /auth/token exchanges "good-code" only, /auth/revoke
// records the revoked token. Both check the client secret's signature and claims.
type fakeApple struct {
	t       *testing.T
	pub     *ecdsa.PublicKey
	mu      sync.Mutex
	revoked []string
	down    bool
}

func (f *fakeApple) checkSecret(r *http.Request) {
	parts := strings.Split(r.PostForm.Get("client_secret"), ".")
	if len(parts) != 3 {
		f.t.Errorf("client_secret is not a JWT")
		return
	}
	sig, _ := base64.RawURLEncoding.DecodeString(parts[2])
	d := sha256.Sum256([]byte(parts[0] + "." + parts[1]))
	if len(sig) != 64 || !ecdsa.Verify(f.pub, d[:], new(big.Int).SetBytes(sig[:32]), new(big.Int).SetBytes(sig[32:])) {
		f.t.Error("client_secret signature invalid")
	}
	var h map[string]string
	var c map[string]any
	hb, _ := base64.RawURLEncoding.DecodeString(parts[0])
	cb, _ := base64.RawURLEncoding.DecodeString(parts[1])
	_ = json.Unmarshal(hb, &h)
	_ = json.Unmarshal(cb, &c)
	if h["alg"] != "ES256" || h["kid"] != "KEY123" || c["iss"] != "TEAM123" || c["aud"] != "https://appleid.apple.com" ||
		c["sub"] != r.PostForm.Get("client_id") {
		f.t.Errorf("client_secret header %v claims %v", h, c)
	}
}

func (f *fakeApple) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if f.down {
		w.WriteHeader(http.StatusServiceUnavailable)
		return
	}
	_ = r.ParseForm()
	f.checkSecret(r)
	switch r.URL.Path {
	case "/auth/token":
		if r.PostForm.Get("grant_type") != "authorization_code" || r.PostForm.Get("code") != "good-code" {
			w.WriteHeader(http.StatusBadRequest)
			_, _ = w.Write([]byte(`{"error":"invalid_grant"}`))
			return
		}
		_, _ = w.Write([]byte(`{"access_token":"at","refresh_token":"rt-` + r.PostForm.Get("client_id") + `","token_type":"bearer"}`))
	case "/auth/revoke":
		if r.PostForm.Get("token_type_hint") != "refresh_token" {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		f.mu.Lock()
		f.revoked = append(f.revoked, r.PostForm.Get("token"))
		f.mu.Unlock()
	default:
		w.WriteHeader(http.StatusNotFound)
	}
}

func TestAppleRevokeCode(t *testing.T) {
	k, pemData := appleKey(t)
	parsed, err := ParseAppleKey(pemData)
	if err != nil || !parsed.Equal(k) {
		t.Fatalf("ParseAppleKey: %v", err)
	}
	fake := &fakeApple{t: t, pub: &k.PublicKey}
	srv := httptest.NewServer(fake)
	defer srv.Close()
	a := &AppleRevoker{TeamID: "TEAM123", KeyID: "KEY123", ClientIDs: []string{"com.example.app", "com.example.web"}, Key: parsed, BaseURL: srv.URL}
	ctx := context.Background()

	if err := a.RevokeCode(ctx, "good-code", ""); err != nil {
		t.Fatal(err)
	}
	if err := a.RevokeCode(ctx, "good-code", "com.example.web"); err != nil {
		t.Fatal(err)
	}
	if strings.Join(fake.revoked, ",") != "rt-com.example.app,rt-com.example.web" {
		t.Fatalf("revoked %v", fake.revoked)
	}
	if err := a.RevokeCode(ctx, "used-code", ""); !errors.Is(err, ErrAppleCodeInvalid) {
		t.Fatalf("bad code: %v", err)
	}
	if err := a.RevokeCode(ctx, "good-code", "com.other"); !errors.Is(err, ErrAppleClientUnknown) {
		t.Fatalf("unknown client: %v", err)
	}
	fake.down = true
	if err := a.RevokeCode(ctx, "good-code", ""); err == nil || errors.Is(err, ErrAppleCodeInvalid) {
		t.Fatalf("Apple down: %v", err)
	}
}
