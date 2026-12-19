package iap

import (
	"context"
	"crypto/ecdsa"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"sync"
	"time"
)

// App Store Server API hosts.
const (
	AppStoreProductionURL = "https://api.storekit.itunes.apple.com"
	AppStoreSandboxURL    = "https://api.storekit-sandbox.itunes.apple.com"
)

// AppStoreAPI calls the App Store Server API with an In-App Purchase key (App Store
// Connect > Users and Access > Integrations). Optional: without it the server relies
// on the signed transactions and the server notifications alone.
type AppStoreAPI struct {
	KeyID, IssuerID, BundleID string
	Key                       *ecdsa.PrivateKey
	ProductionURL, SandboxURL string // overridable in tests
	HTTP                      *http.Client

	mu     sync.Mutex
	token  string
	tokExp time.Time
}

// ParseAppStoreKey reads the .p8 private key (PKCS#8 PEM) of an In-App Purchase key.
func ParseAppStoreKey(pemData []byte) (*ecdsa.PrivateKey, error) {
	block, _ := pem.Decode(pemData)
	if block == nil {
		return nil, errors.New("iap: App Store key is not PEM")
	}
	k, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	if err != nil {
		return nil, fmt.Errorf("iap: App Store key: %w", err)
	}
	ec, ok := k.(*ecdsa.PrivateKey)
	if !ok {
		return nil, errors.New("iap: App Store key is not an EC key")
	}
	return ec, nil
}

// bearer returns a cached ES256 JWT for the API (valid 20 minutes, renewed after 15).
func (a *AppStoreAPI) bearer() (string, error) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.token != "" && time.Now().Before(a.tokExp) {
		return a.token, nil
	}
	now := time.Now()
	h, _ := json.Marshal(map[string]string{"alg": "ES256", "kid": a.KeyID, "typ": "JWT"})
	c, _ := json.Marshal(map[string]any{"iss": a.IssuerID, "iat": now.Unix(), "exp": now.Add(20 * time.Minute).Unix(),
		"aud": "appstoreconnect-v1", "bid": a.BundleID})
	signing := base64.RawURLEncoding.EncodeToString(h) + "." + base64.RawURLEncoding.EncodeToString(c)
	sig, err := signES256(a.Key, signing)
	if err != nil {
		return "", err
	}
	a.token, a.tokExp = signing+"."+sig, now.Add(15*time.Minute)
	return a.token, nil
}

// signES256 returns the JWS signature (raw r||s, base64url) of signing.
func signES256(k *ecdsa.PrivateKey, signing string) (string, error) {
	d := sha256.Sum256([]byte(signing))
	r, s, err := ecdsa.Sign(rand.Reader, k, d[:])
	if err != nil {
		return "", err
	}
	sig := make([]byte, 64)
	r.FillBytes(sig[:32])
	s.FillBytes(sig[32:])
	return base64.RawURLEncoding.EncodeToString(sig), nil
}

// AppleSubscriptionStatus is one subscription of GET /inApps/v1/subscriptions/{id}.
type AppleSubscriptionStatus struct {
	OriginalTransactionID string `json:"originalTransactionId"`
	Status                int    `json:"status"`
	SignedTransactionInfo string `json:"signedTransactionInfo"`
	SignedRenewalInfo     string `json:"signedRenewalInfo"`
}

// ErrNotFound means the store does not know the purchase.
var ErrNotFound = errors.New("iap: purchase not found in the store")

// SubscriptionStatus returns the latest signed transaction and renewal info of the
// subscription chain originalTransactionID. sandbox picks the host.
func (a *AppStoreAPI) SubscriptionStatus(ctx context.Context, originalTransactionID string, sandbox bool) (AppleSubscriptionStatus, error) {
	base := a.ProductionURL
	if base == "" {
		base = AppStoreProductionURL
	}
	if sandbox {
		base = a.SandboxURL
		if base == "" {
			base = AppStoreSandboxURL
		}
	}
	tok, err := a.bearer()
	if err != nil {
		return AppleSubscriptionStatus{}, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, base+"/inApps/v1/subscriptions/"+url.PathEscape(originalTransactionID), nil)
	if err != nil {
		return AppleSubscriptionStatus{}, err
	}
	req.Header.Set("Authorization", "Bearer "+tok)
	hc := a.HTTP
	if hc == nil {
		hc = &http.Client{Timeout: 10 * time.Second}
	}
	resp, err := hc.Do(req)
	if err != nil {
		return AppleSubscriptionStatus{}, err
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	switch {
	case resp.StatusCode == http.StatusNotFound:
		return AppleSubscriptionStatus{}, ErrNotFound
	case resp.StatusCode != http.StatusOK:
		return AppleSubscriptionStatus{}, fmt.Errorf("iap: App Store Server API status %d: %.200s", resp.StatusCode, body)
	}
	var out struct {
		Data []struct {
			LastTransactions []AppleSubscriptionStatus `json:"lastTransactions"`
		} `json:"data"`
	}
	if err := json.Unmarshal(body, &out); err != nil {
		return AppleSubscriptionStatus{}, fmt.Errorf("iap: App Store Server API response: %w", err)
	}
	for _, g := range out.Data {
		for _, t := range g.LastTransactions {
			if t.OriginalTransactionID == originalTransactionID {
				return t, nil
			}
		}
	}
	return AppleSubscriptionStatus{}, ErrNotFound
}
