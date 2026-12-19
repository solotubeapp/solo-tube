package httpapi

import (
	"context"
	"errors"
	"sync"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/auth"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

type fakeAccounts struct {
	mu      sync.Mutex
	deleted []string
	fail    bool
}

func (f *fakeAccounts) DeleteUser(_ context.Context, uid string) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.fail {
		return errors.New("firebase unavailable")
	}
	f.deleted = append(f.deleted, uid)
	return nil
}

type fakeAppleRevoke struct {
	mu    sync.Mutex
	codes []string
	err   error
}

func (f *fakeAppleRevoke) RevokeCode(_ context.Context, code, _ string) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.err != nil {
		return f.err
	}
	f.codes = append(f.codes, code)
	return nil
}

func (e *env) userExists(token string) bool {
	e.t.Helper()
	_, err := e.st.UserIDByFirebaseUID(context.Background(), token)
	if err != nil && !errors.Is(err, store.ErrNotFound) {
		e.t.Fatal(err)
	}
	return err == nil
}

// DELETE /v1/me deletes the data and the Firebase user, answers an error when a step
// fails, and is safe to retry (final review #3).
func TestDeleteAccountDeletesFirebaseUser(t *testing.T) {
	e := setup(t)
	accts := &fakeAccounts{}
	e.api.Accounts = accts
	const tok = "dev:dora"
	e.do("PUT", "/v1/words/zebra", tok, map[string]any{"meaning": "ngựa vằn"}, nil)

	// Firebase fails: the data is gone, the request says so, nothing pretends success.
	accts.fail = true
	var errBody apiError
	if code := e.do("DELETE", "/v1/me", tok, nil, &errBody); code != 502 || errBody.Error.Code != "auth_delete_failed" {
		t.Fatalf("firebase down: %d %+v", code, errBody)
	}
	if e.userExists(tok) {
		t.Fatal("account data kept")
	}
	// The retry (same, still valid ID token) finishes the job.
	accts.fail = false
	if code := e.do("DELETE", "/v1/me", tok, nil, nil); code != 204 {
		t.Fatalf("retry: %d", code)
	}
	if e.userExists(tok) || len(accts.deleted) != 1 || accts.deleted[0] != tok {
		t.Fatalf("after retry: exists=%v firebase=%v", e.userExists(tok), accts.deleted)
	}
	// Retrying once more (the 204 was lost) still answers 204.
	if code := e.do("DELETE", "/v1/me", tok, nil, nil); code != 204 {
		t.Fatalf("second retry: %d", code)
	}
	if code := e.do("DELETE", "/v1/me", tok, map[string]any{"nope": 1}, nil); code != 400 {
		t.Fatalf("unknown body field: %d", code)
	}
}

func TestDeleteAccountRevokesSignInWithApple(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	accts, apple := &fakeAccounts{}, &fakeAppleRevoke{}
	e.api.Accounts, e.api.AppleRevoke = accts, apple
	const tok = "dev:apple-user"
	id := e.userID(tok)
	_, err := e.st.Pool.Exec(ctx, `UPDATE users SET auth_providers = ARRAY['apple.com'] WHERE id = $1`, id)
	must(t, err)

	// No authorization code: nothing is deleted, the app is told to sign in with Apple.
	var errBody apiError
	if code := e.do("DELETE", "/v1/me", tok, nil, &errBody); code != 409 || errBody.Error.Code != "apple_reauth_required" {
		t.Fatalf("no code: %d %+v", code, errBody)
	}
	// Apple refuses the code / Apple is down: still nothing deleted.
	apple.err = auth.ErrAppleCodeInvalid
	if code := e.do("DELETE", "/v1/me", tok, map[string]string{"apple_authorization_code": "old"}, &errBody); code != 400 || errBody.Error.Code != "apple_code_invalid" {
		t.Fatalf("bad code: %d %+v", code, errBody)
	}
	apple.err = errors.New("timeout")
	if code := e.do("DELETE", "/v1/me", tok, map[string]string{"apple_authorization_code": "c1"}, &errBody); code != 502 || errBody.Error.Code != "apple_revoke_failed" {
		t.Fatalf("apple down: %d %+v", code, errBody)
	}
	if !e.userExists(tok) || len(accts.deleted) != 0 {
		t.Fatal("account touched although Apple revocation failed")
	}

	// The token is revoked, then the Firebase step fails: the retry needs no new code.
	apple.err = nil
	accts.fail = true
	if code := e.do("DELETE", "/v1/me", tok, map[string]string{"apple_authorization_code": "c2"}, nil); code != 502 {
		t.Fatalf("firebase down: %d", code)
	}
	accts.fail = false
	if code := e.do("DELETE", "/v1/me", tok, nil, nil); code != 204 {
		t.Fatalf("retry without code: %d", code)
	}
	if len(apple.codes) != 1 || apple.codes[0] != "c2" || e.userExists(tok) || len(accts.deleted) != 1 {
		t.Fatalf("apple %v firebase %v exists %v", apple.codes, accts.deleted, e.userExists(tok))
	}
	if ttl := e.rdb.PTTL(ctx, "acctdel:apple:"+tok).Val(); ttl <= 0 || ttl > appleRevokedFor {
		t.Fatalf("revocation flag ttl %v", ttl)
	}

	// Accounts that never used Apple need no code.
	const other = "dev:google-user"
	e.userID(other)
	if code := e.do("DELETE", "/v1/me", other, nil, nil); code != 204 {
		t.Fatalf("non-Apple account: %d", code)
	}
	// Without a Sign in with Apple key the deletion still goes through (logged).
	e.api.AppleRevoke = nil
	const third = "dev:apple-2"
	_, err = e.st.Pool.Exec(ctx, `UPDATE users SET auth_providers = ARRAY['apple.com'] WHERE id = $1`, e.userID(third))
	must(t, err)
	if code := e.do("DELETE", "/v1/me", third, nil, nil); code != 204 {
		t.Fatalf("apple not configured: %d", code)
	}
}

// A cache miss reads the user and only writes when something changed or last_seen_at
// is stale (final review #11).
func TestResolveUserReadsBeforeWriting(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	id := store.Identity{FirebaseUID: "fb-resolve", Provider: "google.com", Email: "r@example.com", Name: "R"}
	uid, err := e.st.ResolveUser(ctx, id, time.Minute)
	must(t, err)
	updatedAt := func() time.Time {
		var ts time.Time
		must(t, e.st.Pool.QueryRow(ctx, `SELECT updated_at FROM users WHERE id = $1`, uid).Scan(&ts))
		return ts
	}
	first := updatedAt()
	got, err := e.st.ResolveUser(ctx, id, time.Minute)
	if err != nil || got != uid || !updatedAt().Equal(first) {
		t.Fatalf("fresh user written again: %v %v", got, err)
	}
	// A new provider, or a stale last_seen_at, is written.
	id2 := id
	id2.Provider = "password"
	if got, err := e.st.ResolveUser(ctx, id2, time.Minute); err != nil || got != uid || updatedAt().Equal(first) {
		t.Fatalf("provider change not written: %v", err)
	}
	second := updatedAt()
	_, err = e.st.Pool.Exec(ctx, `UPDATE users SET last_seen_at = now() - interval '2 minutes' WHERE id = $1`, uid)
	must(t, err)
	if _, err := e.st.ResolveUser(ctx, id, time.Minute); err != nil || updatedAt().Equal(second) {
		t.Fatalf("stale last_seen_at not refreshed: %v", err)
	}
}
