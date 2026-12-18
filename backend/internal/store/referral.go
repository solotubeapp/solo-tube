package store

import (
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

// Referral rules (product decision: inviter and invitee both get +100 translations).
const (
	// ReferralBonus is the number of bonus translations each side gets.
	ReferralBonus = 100
	// ReferralMaxRewarded caps the invites that earn an inviter a bonus. Friends who
	// join past the cap still get theirs.
	ReferralMaxRewarded = 50
	// ReferralWindow is how long after an account is created it can claim an invite.
	ReferralWindow = 7 * 24 * time.Hour
	// ReferralCodeLen is the length of a generated invite code.
	ReferralCodeLen = 7
)

// referralAlphabet has no 0/O or 1/I, so a code read aloud or typed is unambiguous.
const referralAlphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"

// Reasons an invite cannot be redeemed. Each maps to one API error code.
var (
	ErrInviteSignIn      = errors.New("sign in to claim an invite")
	ErrInviteUnknown     = errors.New("unknown invite code")
	ErrInviteOwnCode     = errors.New("own invite code")
	ErrInviteRedeemed    = errors.New("an invite was already claimed on this account")
	ErrInviteTooLate     = errors.New("invites can only be claimed by new accounts")
	ErrInviteSameDevice  = errors.New("invite claimed on the inviter's device")
	ErrInviteDeviceUsed  = errors.New("an invite was already claimed on this device")
	ErrInviteReciprocate = errors.New("the inviter joined with this account's invite")
)

// NormalizeInviteCode upper-cases a typed code and drops spaces and dashes; it returns
// "" when what is left cannot be a code.
func NormalizeInviteCode(raw string) string {
	var b strings.Builder
	for _, r := range strings.ToUpper(strings.TrimSpace(raw)) {
		switch {
		case r == ' ' || r == '-':
		case (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9'):
			b.WriteRune(r)
		default:
			return ""
		}
	}
	if b.Len() < 4 || b.Len() > 16 {
		return ""
	}
	return b.String()
}

func newInviteCode() (string, error) {
	buf := make([]byte, ReferralCodeLen)
	if _, err := rand.Read(buf); err != nil {
		return "", err
	}
	for i, v := range buf {
		buf[i] = referralAlphabet[int(v)%len(referralAlphabet)] // 256 % 32 == 0: unbiased
	}
	return string(buf), nil
}

// ReferralCode is an account's invite code and its counters.
type ReferralCode struct {
	Code      string    `json:"code"`
	Joined    int       `json:"joined"`
	Rewarded  int       `json:"rewarded"`
	CreatedAt time.Time `json:"created_at"`
}

// EnsureReferralCode returns the account's invite code, creating it on first use.
// Guests have none: an anonymous account gets ErrInviteSignIn.
func (s *Store) EnsureReferralCode(ctx context.Context, user uuid.UUID) (ReferralCode, error) {
	var rc ReferralCode
	err := s.Pool.QueryRow(ctx, `SELECT code, joined, rewarded, created_at FROM referral_codes WHERE user_id = $1`, user).
		Scan(&rc.Code, &rc.Joined, &rc.Rewarded, &rc.CreatedAt)
	if err == nil {
		return rc, nil
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return rc, err
	}
	var anon bool
	if err := s.Pool.QueryRow(ctx, `SELECT is_anonymous FROM users WHERE id = $1 AND deleted_at IS NULL`, user).Scan(&anon); err != nil {
		return rc, notFound(err)
	}
	if anon {
		return rc, ErrInviteSignIn
	}
	for range 8 { // a collision needs ~10^5 codes per try at 32^7; retry a few times anyway
		code, err := newInviteCode()
		if err != nil {
			return rc, err
		}
		err = s.Pool.QueryRow(ctx, `
			INSERT INTO referral_codes (user_id, code) VALUES ($1, $2)
			ON CONFLICT (user_id) DO UPDATE SET user_id = EXCLUDED.user_id -- lost a race: read the winner's row
			RETURNING code, joined, rewarded, created_at`, user, code).Scan(&rc.Code, &rc.Joined, &rc.Rewarded, &rc.CreatedAt)
		if err == nil {
			return rc, nil
		}
		if !IsUniqueViolation(err) {
			return rc, err
		}
	}
	return rc, fmt.Errorf("could not allocate an invite code")
}

// InvitedFriend is one account that joined with the caller's invite.
type InvitedFriend struct {
	Name     string    `json:"name"`
	JoinedAt time.Time `json:"joined_at"`
	Rewarded bool      `json:"rewarded"` // false past the cap
}

// InvitedFriends lists the most recent accounts that joined with the user's invite.
// Only a display name is shown (an initial when there is none), never an email.
func (s *Store) InvitedFriends(ctx context.Context, inviter uuid.UUID, limit int) ([]InvitedFriend, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT COALESCE(NULLIF(u.display_name, ''), ''), r.created_at, r.inviter_bonus > 0
		FROM referral_redemptions r LEFT JOIN users u ON u.id = r.invitee_id
		WHERE r.inviter_id = $1
		ORDER BY r.created_at DESC LIMIT $2`, inviter, limit)
	if err != nil {
		return nil, err
	}
	out, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (InvitedFriend, error) {
		var f InvitedFriend
		err := row.Scan(&f.Name, &f.JoinedAt, &f.Rewarded)
		return f, err
	})
	if out == nil {
		out = []InvitedFriend{}
	}
	return out, err
}

// Redemption is a claimed invite as the invitee sees it.
type Redemption struct {
	Code        string    `json:"code"`
	InviterName string    `json:"inviter_name"`
	Bonus       int       `json:"bonus"`
	RedeemedAt  time.Time `json:"redeemed_at"`
	// InviterRewarded is false when the inviter had reached the cap.
	InviterRewarded bool `json:"inviter_rewarded"`
}

// RedemptionOf returns the invite the account claimed (ErrNotFound when none).
func (s *Store) RedemptionOf(ctx context.Context, invitee uuid.UUID) (Redemption, error) {
	return redemptionOf(ctx, s.Pool, invitee)
}

// RedeemInvite lets a new account claim an invite: both accounts get ReferralBonus
// translations (the inviter only below ReferralMaxRewarded), in one transaction.
//
// Rules: the invitee is signed in (not a guest), at most ReferralWindow old, and has
// never claimed an invite; the code belongs to another live account that did not
// itself join with the invitee's code; the claiming device (deviceID, the app's
// install id) is not one the inviter uses or has used, no device the invitee has used
// belongs to the inviter, and the device has not claimed an invite before.
//
// Claiming the same code again returns the first claim with already = true and grants
// nothing (retries are safe).
func (s *Store) RedeemInvite(ctx context.Context, invitee uuid.UUID, code, deviceID string, now time.Time) (red Redemption, already bool, err error) {
	code = NormalizeInviteCode(code)
	if code == "" {
		return red, false, ErrInviteUnknown
	}
	var dev *string
	if deviceID = strings.TrimSpace(deviceID); deviceID != "" {
		dev = &deviceID
	}
	err = s.Tx(ctx, func(tx pgx.Tx) error {
		// The inviter first, without locks, so both accounts can be locked in id order
		// (two accounts claiming each other's codes at once never deadlock).
		var inviter uuid.UUID
		if err := tx.QueryRow(ctx, `
			SELECT rc.user_id FROM referral_codes rc JOIN users u ON u.id = rc.user_id AND u.deleted_at IS NULL
			WHERE rc.code = $1`, code).Scan(&inviter); err != nil {
			if errors.Is(err, pgx.ErrNoRows) {
				return ErrInviteUnknown
			}
			return err
		}
		type acct struct {
			anon    bool
			created time.Time
		}
		accts := map[uuid.UUID]acct{}
		rows, err := tx.Query(ctx, `
			SELECT id, is_anonymous, created_at FROM users
			WHERE id = ANY($1::uuid[]) AND deleted_at IS NULL ORDER BY id FOR UPDATE`, []uuid.UUID{invitee, inviter})
		if err != nil {
			return err
		}
		for rows.Next() {
			var id uuid.UUID
			var a acct
			if err := rows.Scan(&id, &a.anon, &a.created); err != nil {
				rows.Close()
				return err
			}
			accts[id] = a
		}
		rows.Close()
		if err := rows.Err(); err != nil {
			return err
		}
		me, ok := accts[invitee]
		if !ok {
			return ErrNotFound
		}
		if _, ok := accts[inviter]; !ok {
			return ErrInviteUnknown
		}
		// Already claimed: the same code is a retry, another code is refused.
		prev, err := redemptionOf(ctx, tx, invitee)
		if err == nil {
			if prev.Code == code {
				red, already = prev, true
				return nil
			}
			return ErrInviteRedeemed
		}
		if !errors.Is(err, ErrNotFound) {
			return err
		}
		switch {
		case me.anon:
			return ErrInviteSignIn
		case inviter == invitee:
			return ErrInviteOwnCode
		case now.Sub(me.created) > ReferralWindow:
			return ErrInviteTooLate
		}
		var reciprocal, sameDevice, deviceUsed bool
		if err := tx.QueryRow(ctx, `
			SELECT
				EXISTS (SELECT 1 FROM referral_redemptions WHERE invitee_id = $2 AND inviter_id = $1),
				EXISTS (SELECT 1 FROM user_devices WHERE user_id = $2 AND device_id = $3)
				  OR EXISTS (SELECT 1 FROM user_devices a JOIN user_devices b ON b.device_id = a.device_id
				             WHERE a.user_id = $1 AND b.user_id = $2),
				$3::text IS NOT NULL AND EXISTS (SELECT 1 FROM referral_redemptions WHERE device_id = $3)`,
			invitee, inviter, dev).Scan(&reciprocal, &sameDevice, &deviceUsed); err != nil {
			return err
		}
		switch {
		case reciprocal:
			return ErrInviteReciprocate
		case sameDevice:
			return ErrInviteSameDevice
		case deviceUsed:
			return ErrInviteDeviceUsed
		}
		// The code row lock serialises the inviter's cap.
		var rewarded int
		if err := tx.QueryRow(ctx, `SELECT rewarded FROM referral_codes WHERE code = $1 FOR UPDATE`, code).Scan(&rewarded); err != nil {
			return notFound(err)
		}
		inviterBonus := 0
		if rewarded < ReferralMaxRewarded {
			inviterBonus = ReferralBonus
		}
		if _, err := tx.Exec(ctx, `
			INSERT INTO referral_redemptions (invitee_id, inviter_id, code, device_id, invitee_bonus, inviter_bonus, created_at)
			VALUES ($1, $2, $3, $4, $5, $6, $7)`, invitee, inviter, code, dev, ReferralBonus, inviterBonus, now); err != nil {
			if IsUniqueViolation(err) {
				// A concurrent claim on this device (the invitee row is locked, so it is
				// not a second claim of this account).
				return ErrInviteDeviceUsed
			}
			return err
		}
		if _, err := tx.Exec(ctx, `
			UPDATE users SET bonus_translations = bonus_translations + CASE WHEN id = $1 THEN $3::int ELSE $4::int END, updated_at = now()
			WHERE id IN ($1, $2)`, invitee, inviter, ReferralBonus, inviterBonus); err != nil {
			return err
		}
		if _, err := tx.Exec(ctx, `
			UPDATE referral_codes SET joined = joined + 1, rewarded = rewarded + CASE WHEN $2 > 0 THEN 1 ELSE 0 END
			WHERE code = $1`, code, inviterBonus); err != nil {
			return err
		}
		red, err = redemptionOf(ctx, tx, invitee)
		return err
	})
	return red, already, err
}

func redemptionOf(ctx context.Context, q querier, invitee uuid.UUID) (Redemption, error) {
	var r Redemption
	err := q.QueryRow(ctx, `
		SELECT r.code, COALESCE(u.display_name, ''), r.invitee_bonus, r.created_at, r.inviter_bonus > 0
		FROM referral_redemptions r LEFT JOIN users u ON u.id = r.inviter_id
		WHERE r.invitee_id = $1`, invitee).Scan(&r.Code, &r.InviterName, &r.Bonus, &r.RedeemedAt, &r.InviterRewarded)
	return r, notFound(err)
}

// ReferralInviter is the public face of an invite code on its landing page.
type ReferralInviter struct {
	Code string
	Name string // display name, may be empty
}

// InviterByCode looks up a live account's invite code for the landing page.
func (s *Store) InviterByCode(ctx context.Context, code string) (ReferralInviter, error) {
	code = NormalizeInviteCode(code)
	if code == "" {
		return ReferralInviter{}, ErrNotFound
	}
	var ri ReferralInviter
	err := s.Pool.QueryRow(ctx, `
		SELECT rc.code, u.display_name FROM referral_codes rc JOIN users u ON u.id = rc.user_id AND u.deleted_at IS NULL
		WHERE rc.code = $1`, code).Scan(&ri.Code, &ri.Name)
	return ri, notFound(err)
}

// BonusTranslations returns the account's remaining bonus translations.
func (s *Store) BonusTranslations(ctx context.Context, user uuid.UUID) (int, error) {
	var n int
	err := s.Pool.QueryRow(ctx, `SELECT bonus_translations FROM users WHERE id = $1`, user).Scan(&n)
	return n, notFound(err)
}
