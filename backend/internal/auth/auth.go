// Package auth verifies Firebase ID tokens and runs the email one-time-code sign-in.
//
// Every app install signs in to Firebase (anonymously first). Google and Apple are linked
// to that same Firebase user in the app, so history carries over. Email OTP is done by
// this backend, which then mints a Firebase custom token for the app.
package auth

import (
	"context"
	"errors"
	"fmt"
	"strings"

	firebase "firebase.google.com/go/v4"
	fbauth "firebase.google.com/go/v4/auth"
	"google.golang.org/api/option"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// ErrUnauthenticated is returned for a missing or invalid token.
var ErrUnauthenticated = errors.New("unauthenticated")

// Verifier turns a bearer token into an identity.
type Verifier interface {
	Verify(ctx context.Context, token string) (store.Identity, error)
}

// TokenMinter creates Firebase custom tokens (needs service-account credentials).
type TokenMinter interface {
	CustomToken(ctx context.Context, uid string) (string, error)
}

// Firebase verifies ID tokens against Google's public keys. Verification needs only the
// project id; minting custom tokens additionally needs credentials (ADC).
type Firebase struct {
	client    *fbauth.Client
	canMint   bool
	projectID string
}

// NewFirebase builds the verifier. withCredentials enables custom-token minting.
func NewFirebase(ctx context.Context, projectID string, withCredentials bool) (*Firebase, error) {
	var opts []option.ClientOption
	if !withCredentials {
		opts = append(opts, option.WithoutAuthentication())
	}
	// NewApp only fails when it has to read the config file, i.e. for a nil config.
	app, _ := firebase.NewApp(ctx, &firebase.Config{ProjectID: projectID}, opts...)
	c, err := app.Auth(ctx)
	if err != nil {
		return nil, fmt.Errorf("firebase auth: %w", err)
	}
	return &Firebase{client: c, canMint: withCredentials, projectID: projectID}, nil
}

// Verify checks signature, audience, issuer and expiry.
func (f *Firebase) Verify(ctx context.Context, token string) (store.Identity, error) {
	t, err := f.client.VerifyIDToken(ctx, token)
	if err != nil {
		return store.Identity{}, fmt.Errorf("%w: %v", ErrUnauthenticated, err)
	}
	id := store.Identity{FirebaseUID: t.UID, Provider: t.Firebase.SignInProvider}
	id.Anonymous = t.Firebase.SignInProvider == "anonymous"
	if v, ok := t.Claims["email"].(string); ok {
		if verified, _ := t.Claims["email_verified"].(bool); verified || t.Firebase.SignInProvider == "custom" {
			id.Email = strings.ToLower(v)
		}
	}
	if v, ok := t.Claims["name"].(string); ok {
		id.Name = v
	}
	if v, ok := t.Claims["picture"].(string); ok {
		id.Picture = v
	}
	// Custom tokens minted after an email OTP carry the provider in a claim.
	if p, ok := t.Claims["st_provider"].(string); ok && p != "" {
		id.Provider = p
		id.Anonymous = false
	}
	if e, ok := t.Claims["st_email"].(string); ok && e != "" {
		id.Email = strings.ToLower(e)
	}
	return id, nil
}

// CustomToken mints a token for the email-OTP flow.
func (f *Firebase) CustomToken(ctx context.Context, uid string) (string, error) {
	if !f.canMint {
		return "", errors.New("custom tokens need service-account credentials (GOOGLE_APPLICATION_CREDENTIALS)")
	}
	return f.client.CustomToken(ctx, uid)
}

// CustomTokenWithEmail mints a token whose claims carry the verified email.
func (f *Firebase) CustomTokenWithEmail(ctx context.Context, uid, email string) (string, error) {
	if !f.canMint {
		return "", errors.New("custom tokens need service-account credentials (GOOGLE_APPLICATION_CREDENTIALS)")
	}
	return f.client.CustomTokenWithClaims(ctx, uid, map[string]any{"st_provider": "email", "st_email": email})
}

// CanDeleteUsers reports whether DeleteUser works (it needs service-account credentials).
func (f *Firebase) CanDeleteUsers() bool { return f.canMint }

// DeleteUser removes the Firebase Auth user (account deletion). A user that does not
// exist (deleted by an earlier attempt) is not an error, so retries are safe.
func (f *Firebase) DeleteUser(ctx context.Context, uid string) error {
	if !f.canMint {
		return errors.New("deleting Firebase users needs service-account credentials (GOOGLE_APPLICATION_CREDENTIALS)")
	}
	if err := f.client.DeleteUser(ctx, uid); err != nil && !fbauth.IsUserNotFound(err) {
		return fmt.Errorf("delete firebase user: %w", err)
	}
	return nil
}

// DevVerifier accepts "dev:<uid>" tokens. Only wired up when APP_ENV=dev and
// AUTH_DEV_BYPASS=true (config refuses it elsewhere); it wraps a real verifier.
type DevVerifier struct {
	Next Verifier
}

// Verify implements Verifier.
func (d DevVerifier) Verify(ctx context.Context, token string) (store.Identity, error) {
	if uid, ok := strings.CutPrefix(token, "dev:"); ok && uid != "" && len(uid) <= 64 {
		anon := strings.HasPrefix(uid, "anon-")
		return store.Identity{FirebaseUID: "dev:" + uid, Anonymous: anon, Provider: map[bool]string{true: "anonymous", false: "dev"}[anon]}, nil
	}
	if d.Next == nil {
		return store.Identity{}, ErrUnauthenticated
	}
	return d.Next.Verify(ctx, token)
}
