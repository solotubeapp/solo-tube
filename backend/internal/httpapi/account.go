package httpapi

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"slices"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/auth"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// AccountDeleter removes the sign-in account (Firebase Auth user). Deleting a user that
// no longer exists must succeed, so a retried deletion finishes cleanly.
type AccountDeleter interface {
	DeleteUser(ctx context.Context, uid string) error
}

// AppleRevoker revokes the Sign in with Apple tokens behind an authorization code
// (auth.AppleRevoker).
type AppleRevoker interface {
	RevokeCode(ctx context.Context, code, clientID string) error
}

// appleProvider is Firebase's sign-in provider id for Sign in with Apple.
const appleProvider = "apple.com"

// appleRevokedFor remembers, per Firebase uid, that an earlier attempt of this deletion
// already revoked the Apple tokens: a retry after a later step failed does not need
// another authorization code (each code works once, for 5 minutes).
const appleRevokedFor = 24 * time.Hour

// deleteMe is DELETE /v1/me (final review #3). Every step either succeeds or the
// request fails with a specific error the app can show, and the whole request is safe
// to retry until it answers 204:
//
//  1. Sign in with Apple (only when the account used Apple and a Sign in with Apple
//     key is configured): the body must carry a fresh authorization code
//     {"apple_authorization_code": "...", "apple_client_id": "..." (optional)}, which
//     is exchanged and revoked at Apple (guideline 5.1.1(v)). Without one: 409
//     apple_reauth_required, nothing is deleted. A refused code: 400 apple_code_invalid.
//     Apple unreachable: 502 apple_revoke_failed.
//  2. Our data: the user row and everything hanging off it (store.DeleteUser). 500
//     delete_failed on error.
//  3. The Firebase Auth user(s), when service-account credentials are configured. 502
//     auth_delete_failed on error: the data is gone already; a retry (the app's ID
//     token stays valid for up to an hour) re-runs the deletion and finishes this step.
func (s *Server) deleteMe(w http.ResponseWriter, r *http.Request) {
	var b struct {
		AppleCode     string `json:"apple_authorization_code"`
		AppleClientID string `json:"apple_client_id"`
	}
	raw, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 8<<10))
	if err != nil {
		writeErr(w, http.StatusBadRequest, "bad_request", "body too large")
		return
	}
	if len(bytes.TrimSpace(raw)) > 0 {
		dec := json.NewDecoder(bytes.NewReader(raw))
		dec.DisallowUnknownFields()
		if err := dec.Decode(&b); err != nil {
			writeErr(w, http.StatusBadRequest, "bad_request", "invalid JSON body: "+clip(err.Error(), 200))
			return
		}
	}
	ctx := r.Context()
	c := caller(r)
	u, err := s.Store.GetUser(ctx, c.ID)
	if err != nil && !errors.Is(err, store.ErrNotFound) { // not found: deleted by a parallel retry
		s.internal(w, r, err)
		return
	}
	uids := []string{c.Identity.FirebaseUID}
	if u.FirebaseUID != "" && u.FirebaseUID != c.Identity.FirebaseUID {
		uids = append(uids, u.FirebaseUID) // the account was first made with another sign-in method
	}

	// 1. Sign in with Apple.
	if c.Identity.Provider == appleProvider || slices.Contains(u.Providers, appleProvider) {
		if !s.revokeApple(w, r, c.Identity.FirebaseUID, b.AppleCode, b.AppleClientID) {
			return
		}
	}

	// 2. Our data. Detached from the request: once started, a client that hangs up
	// must not leave half of it done.
	work := context.WithoutCancel(ctx)
	if err := s.Store.DeleteUser(work, c.ID); err != nil {
		s.Log.Error("delete account data", "err", err)
		writeErr(w, http.StatusInternalServerError, "delete_failed", "could not delete the account, try again")
		return
	}
	s.users.drop(c.ID)
	s.deviceSeen.drop(c.ID)
	s.deviceBadKey.drop(c.ID)
	s.Feed.Invalidate(work, c.ID)

	// 3. The sign-in account.
	if s.Accounts != nil {
		for _, uid := range uids {
			if err := s.Accounts.DeleteUser(work, uid); err != nil {
				s.Log.Error("delete firebase user", "err", err)
				writeErr(w, http.StatusBadGateway, "auth_delete_failed", "your data was deleted but the sign-in account could not be removed, try again")
				return
			}
		}
	} else {
		s.Log.Warn("account deleted without its Firebase user (no service-account credentials)")
	}
	w.WriteHeader(http.StatusNoContent)
}

// revokeApple runs step 1 of deleteMe; false means it has answered the request.
func (s *Server) revokeApple(w http.ResponseWriter, r *http.Request, firebaseUID, code, clientID string) bool {
	if s.AppleRevoke == nil {
		s.Log.Warn("Sign in with Apple account deleted without token revocation (APPLE_SIGNIN_KEY_ID not configured)")
		return true
	}
	ctx := r.Context()
	flag := "acctdel:apple:" + firebaseUID
	if n, err := s.Redis.Exists(ctx, flag).Result(); err == nil && n > 0 {
		return true
	}
	if code == "" {
		writeErr(w, http.StatusConflict, "apple_reauth_required", "sign in with Apple again to confirm deleting your account")
		return false
	}
	err := s.AppleRevoke.RevokeCode(ctx, clip(code, 2048), clip(clientID, 256))
	switch {
	case errors.Is(err, auth.ErrAppleCodeInvalid), errors.Is(err, auth.ErrAppleClientUnknown):
		writeErr(w, http.StatusBadRequest, "apple_code_invalid", "the Sign in with Apple confirmation expired, sign in with Apple again")
		return false
	case err != nil:
		s.Log.Error("apple token revocation", "err", err)
		writeErr(w, http.StatusBadGateway, "apple_revoke_failed", "could not reach Apple to sign you out, try again")
		return false
	}
	if err := s.Redis.Set(context.WithoutCancel(ctx), flag, 1, appleRevokedFor).Err(); err != nil {
		s.Log.Warn("remember apple revocation", "err", err)
	}
	return true
}
