package httpapi

import (
	"errors"
	"net/http"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// ---------------------------------------------------------------- invite friends (wave 3)

// maxFriendsListed is how many invited friends the Invite screen lists.
const maxFriendsListed = 50

type referralResp struct {
	Code        string                `json:"code"`
	URL         string                `json:"url"`
	Joined      int                   `json:"joined"`
	Rewarded    int                   `json:"rewarded"`
	Pending     int                   `json:"pending"` // friends whose +100 for the inviter waits for their first real use
	BonusEarned int                   `json:"bonus_earned"`
	Reward      int                   `json:"reward"`
	MaxRewarded int                   `json:"max_rewarded"`
	Friends     []store.InvitedFriend `json:"friends"`
	// The invite this account claimed (null when none), and whether it still can.
	Redeemed    *store.Redemption `json:"redeemed"`
	CanRedeem   bool              `json:"can_redeem"`
	RedeemUntil *time.Time        `json:"redeem_until"`
	// Bonus translations left on the account (all sources).
	BonusTranslations int `json:"bonus_translations"`
}

func (s *Server) inviteURL(code string) string { return s.Cfg.ShareBaseURL + "/i/" + code }

// getReferral serves GET /v1/referral: the caller's invite code (made on first use),
// what it earned, and the invite they claimed. Guests get 403 sign_in_required.
func (s *Server) getReferral(w http.ResponseWriter, r *http.Request) {
	c := caller(r)
	u, err := s.Store.GetUser(r.Context(), c.ID)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	if u.IsAnonymous {
		writeErr(w, http.StatusForbidden, "sign_in_required", "sign in to get an invite link")
		return
	}
	// Pay what friends earned since the hourly job last ran, so the screen is current.
	if _, _, err := s.Store.ReleaseReferralRewards(r.Context(), &c.ID, time.Now(), maxFriendsListed); err != nil {
		s.Log.Warn("release referral rewards", "err", err)
	}
	rc, err := s.Store.EnsureReferralCode(r.Context(), c.ID)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	friends, err := s.Store.InvitedFriends(r.Context(), c.ID, maxFriendsListed)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	bonus, err := s.Store.BonusTranslations(r.Context(), c.ID)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	resp := referralResp{
		Code: rc.Code, URL: s.inviteURL(rc.Code), Joined: rc.Joined, Rewarded: rc.Rewarded, Pending: rc.Pending,
		BonusEarned: rc.Rewarded * store.ReferralBonus, Reward: store.ReferralBonus, MaxRewarded: store.ReferralMaxRewarded,
		Friends: friends, BonusTranslations: bonus,
	}
	switch red, err := s.Store.RedemptionOf(r.Context(), c.ID); {
	case err == nil:
		resp.Redeemed = &red
	case !errors.Is(err, store.ErrNotFound):
		s.internal(w, r, err)
		return
	default:
		until := u.CreatedAt.Add(store.ReferralWindow)
		if time.Now().Before(until) {
			resp.CanRedeem, resp.RedeemUntil = true, &until
		}
	}
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, resp)
}

// redeemErrors maps the store's refusals to API errors.
var redeemErrors = []struct {
	err    error
	status int
	code   string
}{
	{store.ErrInviteSignIn, http.StatusForbidden, "sign_in_required"},
	{store.ErrInviteUnknown, http.StatusNotFound, "unknown_code"},
	{store.ErrInviteOwnCode, http.StatusConflict, "own_code"},
	{store.ErrInviteRedeemed, http.StatusConflict, "already_redeemed"},
	{store.ErrInviteTooLate, http.StatusConflict, "too_late"},
	{store.ErrInviteSameDevice, http.StatusConflict, "same_device"},
	{store.ErrInviteDeviceUsed, http.StatusConflict, "device_used"},
	{store.ErrInviteReciprocate, http.StatusConflict, "reciprocal"},
	{store.ErrInviteNoDevice, http.StatusBadRequest, "device_required"},
}

// postRedeem serves POST /v1/referral/redeem {code}: a new account claims an invite.
// The install id (X-Device-Id, required) is checked against the inviter's devices, the
// client IP against the inviter's other claims of the day. Claiming the same code again
// answers 200 with "already": true and grants nothing.
func (s *Server) postRedeem(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Code string `json:"code"`
	}
	if !decode(w, r, 1<<10, &b) {
		return
	}
	c := caller(r)
	if c.Identity.Anonymous {
		writeErr(w, http.StatusForbidden, "sign_in_required", store.ErrInviteSignIn.Error())
		return
	}
	red, already, err := s.Store.RedeemInvite(r.Context(), c.ID, b.Code, c.DeviceID, clientIP(r), time.Now())
	for _, e := range redeemErrors {
		if errors.Is(err, e.err) {
			writeErr(w, e.status, e.code, e.err.Error())
			return
		}
	}
	if err != nil {
		s.internal(w, r, err)
		return
	}
	bonus, err := s.Store.BonusTranslations(r.Context(), c.ID)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"redeemed": red, "already": already, "bonus_translations": bonus})
}
