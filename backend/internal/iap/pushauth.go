package iap

import (
	"context"
	"crypto"
	"crypto/rsa"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math/big"
	"net/http"
	"strings"
	"sync"
	"time"
)

// GoogleCertsURL serves the keys that sign Google OIDC tokens (Pub/Sub push auth).
const GoogleCertsURL = "https://www.googleapis.com/oauth2/v3/certs"

// ErrPushAuth means a Pub/Sub push did not carry a valid Google OIDC token.
var ErrPushAuth = errors.New("iap: push not authenticated")

// PushVerifier checks the OIDC token Pub/Sub sends with authenticated push
// subscriptions (Authorization: Bearer <JWT>): RS256 signed by Google, for Audience,
// issued to the push subscription's service account Email.
type PushVerifier struct {
	Audience string
	Email    string // empty: any Google service account (not recommended)
	CertsURL string // GoogleCertsURL by default (tests serve their own)
	HTTP     *http.Client
	Now      func() time.Time

	mu      sync.Mutex
	keys    map[string]*rsa.PublicKey
	fetched time.Time
}

const pushClockSkew = 2 * time.Minute

func (v *PushVerifier) now() time.Time {
	if v.Now != nil {
		return v.Now()
	}
	return time.Now()
}

// Verify checks the token.
func (v *PushVerifier) Verify(ctx context.Context, token string) error {
	parts := strings.Split(token, ".")
	if len(parts) != 3 {
		return ErrPushAuth
	}
	var h struct {
		Alg string `json:"alg"`
		Kid string `json:"kid"`
	}
	if err := decodeSegment(parts[0], &h); err != nil || h.Alg != "RS256" {
		return ErrPushAuth
	}
	key, err := v.key(ctx, h.Kid)
	if err != nil {
		return err
	}
	sig, err := base64.RawURLEncoding.DecodeString(parts[2])
	if err != nil {
		return ErrPushAuth
	}
	d := sha256.Sum256([]byte(parts[0] + "." + parts[1]))
	if rsa.VerifyPKCS1v15(key, crypto.SHA256, d[:], sig) != nil {
		return fmt.Errorf("%w: bad signature", ErrPushAuth)
	}
	var c struct {
		Iss           string `json:"iss"`
		Aud           string `json:"aud"`
		Exp           int64  `json:"exp"`
		Iat           int64  `json:"iat"`
		Email         string `json:"email"`
		EmailVerified bool   `json:"email_verified"`
	}
	if err := decodeSegment(parts[1], &c); err != nil {
		return ErrPushAuth
	}
	now := v.now()
	switch {
	case c.Iss != "accounts.google.com" && c.Iss != "https://accounts.google.com":
		return fmt.Errorf("%w: issuer %q", ErrPushAuth, c.Iss)
	case c.Aud != v.Audience:
		return fmt.Errorf("%w: audience %q", ErrPushAuth, c.Aud)
	case now.After(time.Unix(c.Exp, 0).Add(pushClockSkew)):
		return fmt.Errorf("%w: expired", ErrPushAuth)
	case time.Unix(c.Iat, 0).After(now.Add(pushClockSkew)):
		return fmt.Errorf("%w: issued in the future", ErrPushAuth)
	case v.Email != "" && (c.Email != v.Email || !c.EmailVerified):
		return fmt.Errorf("%w: service account %q", ErrPushAuth, c.Email)
	}
	return nil
}

func decodeSegment(seg string, v any) error {
	raw, err := base64.RawURLEncoding.DecodeString(seg)
	if err != nil {
		return err
	}
	return json.Unmarshal(raw, v)
}

// key returns the signing key kid, refreshing Google's key set when kid is unknown
// (at most once a minute) or the cached set is older than an hour.
func (v *PushVerifier) key(ctx context.Context, kid string) (*rsa.PublicKey, error) {
	v.mu.Lock()
	defer v.mu.Unlock()
	if k, ok := v.keys[kid]; ok && time.Since(v.fetched) < time.Hour {
		return k, nil
	}
	if time.Since(v.fetched) > time.Minute || v.keys == nil {
		if err := v.fetch(ctx); err != nil {
			if k, ok := v.keys[kid]; ok {
				return k, nil // keep using the cached key while Google is unreachable
			}
			return nil, err
		}
	}
	if k, ok := v.keys[kid]; ok {
		return k, nil
	}
	return nil, fmt.Errorf("%w: unknown key %q", ErrPushAuth, kid)
}

func (v *PushVerifier) fetch(ctx context.Context) error {
	u := v.CertsURL
	if u == "" {
		u = GoogleCertsURL
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return err
	}
	hc := v.HTTP
	if hc == nil {
		hc = &http.Client{Timeout: 10 * time.Second}
	}
	resp, err := hc.Do(req)
	if err != nil {
		return fmt.Errorf("iap: google certs: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("iap: google certs: status %d", resp.StatusCode)
	}
	var set struct {
		Keys []struct {
			Kid string `json:"kid"`
			Kty string `json:"kty"`
			N   string `json:"n"`
			E   string `json:"e"`
		} `json:"keys"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&set); err != nil {
		return fmt.Errorf("iap: google certs: %w", err)
	}
	keys := map[string]*rsa.PublicKey{}
	for _, k := range set.Keys {
		if k.Kty != "RSA" {
			continue
		}
		n, err1 := base64.RawURLEncoding.DecodeString(k.N)
		e, err2 := base64.RawURLEncoding.DecodeString(k.E)
		if err1 != nil || err2 != nil || len(e) > 4 {
			continue
		}
		keys[k.Kid] = &rsa.PublicKey{N: new(big.Int).SetBytes(n), E: int(new(big.Int).SetBytes(e).Int64())}
	}
	v.keys, v.fetched = keys, time.Now()
	return nil
}
