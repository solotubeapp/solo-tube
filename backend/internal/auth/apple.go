package auth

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
	"slices"
	"strings"
	"time"
)

// Sign in with Apple token revocation (App Store Review Guideline 5.1.1(v): an app that
// offers Sign in with Apple must revoke the user's tokens when the account is deleted).
//
// Firebase keeps no Apple refresh token we could revoke, so the app signs in with Apple
// once more when the learner confirms the deletion and sends the fresh authorization
// code; the server exchanges it at appleid.apple.com/auth/token and revokes the refresh
// token it gets at /auth/revoke. Both calls authenticate with a client secret: an ES256
// JWT signed with the Sign in with Apple key (Certificates, Identifiers & Profiles >
// Keys), whose subject is the client id the code was issued to (the iOS bundle id, or a
// Services id for web sign-in).

// Errors of the Apple revocation.
var (
	// ErrAppleCodeInvalid: the authorization code was refused (expired, used, or issued
	// to another client). The app should ask the learner to sign in with Apple again.
	ErrAppleCodeInvalid = errors.New("apple authorization code invalid or expired")
	// ErrAppleClientUnknown: the code names a client id this server is not set up for.
	ErrAppleClientUnknown = errors.New("apple client id not configured")
)

// AppleRevoker exchanges a Sign in with Apple authorization code and revokes the token.
type AppleRevoker struct {
	TeamID    string
	KeyID     string
	ClientIDs []string // allowed client ids; the first is the default
	Key       *ecdsa.PrivateKey
	HTTP      *http.Client // nil: a client with a 15 s timeout
	BaseURL   string       // "" = https://appleid.apple.com (tests point it elsewhere)
}

// ParseAppleKey reads a .p8 (PKCS#8 EC P-256) private key.
func ParseAppleKey(pemData []byte) (*ecdsa.PrivateKey, error) {
	block, _ := pem.Decode(pemData)
	if block == nil {
		return nil, errors.New("apple key is not PEM")
	}
	k, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	if err != nil {
		return nil, fmt.Errorf("apple key: %w", err)
	}
	ec, ok := k.(*ecdsa.PrivateKey)
	if !ok {
		return nil, errors.New("apple key is not an EC key")
	}
	return ec, nil
}

// RevokeCode exchanges code (issued to clientID, "" for the default) for a refresh
// token and revokes it, which also ends the app's Apple sign-in for this user.
func (a *AppleRevoker) RevokeCode(ctx context.Context, code, clientID string) error {
	if clientID == "" && len(a.ClientIDs) > 0 {
		clientID = a.ClientIDs[0]
	}
	if clientID == "" || !slices.Contains(a.ClientIDs, clientID) {
		return ErrAppleClientUnknown
	}
	secret, err := a.clientSecret(clientID, time.Now())
	if err != nil {
		return err
	}
	var tok struct {
		RefreshToken string `json:"refresh_token"`
		AccessToken  string `json:"access_token"`
		Error        string `json:"error"`
	}
	status, err := a.post(ctx, "/auth/token", url.Values{
		"client_id": {clientID}, "client_secret": {secret}, "code": {code}, "grant_type": {"authorization_code"},
	}, &tok)
	if err != nil {
		return err
	}
	if tok.Error == "invalid_grant" {
		return ErrAppleCodeInvalid
	}
	if status != http.StatusOK || tok.Error != "" {
		return fmt.Errorf("apple token exchange: HTTP %d %s", status, tok.Error)
	}
	token, hint := tok.RefreshToken, "refresh_token"
	if token == "" {
		token, hint = tok.AccessToken, "access_token"
	}
	if token == "" {
		return errors.New("apple token exchange: no token in the answer")
	}
	var rev struct {
		Error string `json:"error"`
	}
	status, err = a.post(ctx, "/auth/revoke", url.Values{
		"client_id": {clientID}, "client_secret": {secret}, "token": {token}, "token_type_hint": {hint},
	}, &rev)
	if err != nil {
		return err
	}
	if status != http.StatusOK {
		return fmt.Errorf("apple revoke: HTTP %d %s", status, rev.Error)
	}
	return nil
}

func (a *AppleRevoker) post(ctx context.Context, path string, form url.Values, out any) (int, error) {
	base := a.BaseURL
	if base == "" {
		base = "https://appleid.apple.com"
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, strings.TrimRight(base, "/")+path, strings.NewReader(form.Encode()))
	if err != nil {
		return 0, err
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	hc := a.HTTP
	if hc == nil {
		hc = &http.Client{Timeout: 15 * time.Second}
	}
	res, err := hc.Do(req)
	if err != nil {
		return 0, fmt.Errorf("apple %s: %w", path, err)
	}
	defer res.Body.Close()
	body, err := io.ReadAll(io.LimitReader(res.Body, 64<<10))
	if err != nil {
		return res.StatusCode, err
	}
	if len(body) > 0 {
		_ = json.Unmarshal(body, out) // revoke answers an empty body; errors carry {"error": ...}
	}
	return res.StatusCode, nil
}

// clientSecret is the ES256 JWT Apple expects as client_secret (valid 5 minutes).
func (a *AppleRevoker) clientSecret(clientID string, now time.Time) (string, error) {
	h, _ := json.Marshal(map[string]string{"alg": "ES256", "kid": a.KeyID, "typ": "JWT"})
	c, _ := json.Marshal(map[string]any{"iss": a.TeamID, "iat": now.Unix(), "exp": now.Add(5 * time.Minute).Unix(),
		"aud": "https://appleid.apple.com", "sub": clientID})
	signing := base64.RawURLEncoding.EncodeToString(h) + "." + base64.RawURLEncoding.EncodeToString(c)
	d := sha256.Sum256([]byte(signing))
	r, s, err := ecdsa.Sign(rand.Reader, a.Key, d[:])
	if err != nil {
		return "", err
	}
	sig := make([]byte, 64)
	r.FillBytes(sig[:32])
	s.FillBytes(sig[32:])
	return signing + "." + base64.RawURLEncoding.EncodeToString(sig), nil
}
