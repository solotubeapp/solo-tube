package store

import (
	"context"
	"errors"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

// Premium through In-App Purchase (wave 3). Every store subscription chain is one row
// of subscriptions, written only from state the server verified with the store
// (internal/iap). users.premium_until is derived from those rows by RecomputePremium,
// so a replayed or late store notification can never extend or cut Premium wrongly.

// Subscription statuses.
const (
	SubActive       = "active"        // paid or in the free trial, renews or runs to expires_at
	SubGrace        = "grace"         // renewal failed, the store's grace period keeps access
	SubBillingRetry = "billing_retry" // renewal failed, no access while the store retries
	SubOnHold       = "on_hold"       // Google account hold: no access
	SubPaused       = "paused"        // Google pause: no access
	SubExpired      = "expired"
	SubRevoked      = "revoked"  // refunded or revoked (family sharing removed)
	SubReplaced     = "replaced" // Google: superseded by an upgrade / downgrade token
	SubPending      = "pending"  // payment not completed yet (Google pending purchase)
)

// ErrPurchaseOwned means the purchase is already linked to another signed-in account.
var ErrPurchaseOwned = errors.New("purchase belongs to another account")

// Subscription is the verified state of one store subscription chain.
type Subscription struct {
	Platform    string     `json:"platform"` // apple | google
	OriginalID  string     `json:"-"`
	ProductID   string     `json:"product_id"`
	Status      string     `json:"status"`
	ExpiresAt   *time.Time `json:"expires_at"`
	GraceUntil  *time.Time `json:"grace_until,omitempty"`
	AutoRenew   bool       `json:"auto_renew"`
	IsTrial     bool       `json:"is_trial"`
	RevokedAt   *time.Time `json:"-"`
	Environment string     `json:"environment"` // production | sandbox (App Store sandbox / TestFlight, Play test purchase)
	LatestTxnID string     `json:"-"`
	LinkedID    string     `json:"-"` // Google: the purchase token this one replaced
	// StateAt is the store time of this state: the purchase date of the transaction it
	// describes (Apple) or when the store was asked (Google). Newer wins.
	StateAt time.Time `json:"-"`
	// SignedAt breaks ties between states of the same transaction (refund, renewal
	// preference, billing retry): when the store signed them. Zero: unknown (oldest).
	SignedAt time.Time `json:"-"`
	// DeviceOnly marks a state read only from a payload the app sent, without asking
	// the store: it can add a transaction (a purchase, a renewal) but never change the
	// stored state of the same transaction (e.g. reverse a refund the store reported).
	DeviceOnly bool `json:"-"`
}

// EntitledUntil is when the subscription's access ends (nil: it gives none).
func (s Subscription) EntitledUntil() *time.Time {
	switch s.Status {
	case SubActive, SubExpired:
		return s.ExpiresAt
	case SubGrace:
		if s.GraceUntil != nil && (s.ExpiresAt == nil || s.GraceUntil.After(*s.ExpiresAt)) {
			return s.GraceUntil
		}
		return s.ExpiresAt
	}
	return nil
}

// AsOf is the subscription as it stands at now. Its status was computed when the
// store last reported; a period that has ended since without a newer store event
// (a late or lost notification) reads as expired, not as "renews on <a past date>".
func (s Subscription) AsOf(now time.Time) Subscription {
	if s.Status != SubActive && s.Status != SubGrace {
		return s
	}
	if end := s.EntitledUntil(); end == nil || !end.After(now) {
		s.Status, s.AutoRenew, s.GraceUntil = SubExpired, false, nil
	}
	return s
}

// SaveResult is what SaveSubscription stored.
type SaveResult struct {
	Sub          Subscription
	UserID       *uuid.UUID // owner after the save (nil: not linked to an account yet)
	PremiumUntil *time.Time // the owner's recomputed premium_until
	Stale        bool       // the store state was older than the stored one and was not applied
}

// unixEpoch is the stored state_signed_at of a state without a signing time.
var unixEpoch = time.Unix(0, 0).UTC()

// older reports whether the store state (at, signed) is older than the stored one
// (saveSubscription has replaced a zero signed by unixEpoch, as stored).
func older(at, signed, storedAt, storedSigned time.Time) bool {
	return at.Before(storedAt) || (at.Equal(storedAt) && signed.Before(storedSigned))
}

// SaveSubscription stores a verified subscription state and recomputes Premium.
//
// claimer is the signed-in caller that sent the purchase from the app (nil for server
// notifications). A purchase is linked to one account: a claimer may take it over only
// from nobody, from a deleted account or from a guest (anonymous) account, never from
// another signed-in account (ErrPurchaseOwned). hint is the account the store says
// the purchase was made for (Apple appAccountToken, Google obfuscatedExternalAccountId):
// a notification that arrives before the app sent the purchase links it there, and a
// purchase made for another live signed-in account is linked to that account, not to
// the claimer (who gets ErrPurchaseOwned; the result describes the save).
//
// States are applied in store order: one older than the stored state (by StateAt,
// then SignedAt) is not applied (Stale), so replays and late notifications converge.
func (s *Store) SaveSubscription(ctx context.Context, sub Subscription, claimer, hint *uuid.UUID) (SaveResult, error) {
	var res SaveResult
	var owned bool
	err := s.Tx(ctx, func(tx pgx.Tx) error {
		var err error
		res, owned, err = saveSubscription(ctx, tx, sub, claimer, hint)
		return err
	})
	if err == nil && owned {
		err = ErrPurchaseOwned
	}
	return res, err
}

// SaveNotifiedSubscription applies the subscription state of a store notification
// (claimer nil) and records the notification in the same transaction. fresh is false
// when the notification was applied before (the store redelivers until it gets a
// 2xx); then nothing changes. A concurrent delivery of the same notification waits
// for the first one's transaction, so it is never acknowledged before the state is
// stored, and a failed attempt leaves no record behind.
func (s *Store) SaveNotifiedSubscription(ctx context.Context, platform, id, kind string, sub Subscription, hint *uuid.UUID) (res SaveResult, fresh bool, err error) {
	err = s.Tx(ctx, func(tx pgx.Tx) error {
		tag, err := tx.Exec(ctx, `
			INSERT INTO iap_notifications (platform, id, kind, original_id) VALUES ($1, $2, $3, $4)
			ON CONFLICT DO NOTHING`, platform, id, kind, sub.OriginalID)
		if err != nil || tag.RowsAffected() == 0 {
			return err
		}
		fresh = true
		res, _, err = saveSubscription(ctx, tx, sub, nil, hint)
		return err
	})
	return res, fresh, err
}

// NotificationSeen reports a store notification that was already applied (lets a
// redelivery skip the store API call).
func (s *Store) NotificationSeen(ctx context.Context, platform, id string) (bool, error) {
	var seen bool
	err := s.db.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM iap_notifications WHERE platform = $1 AND id = $2)`, platform, id).Scan(&seen)
	return seen, err
}

// liveAccount reports a user that exists and is signed in (not a guest).
func liveAccount(ctx context.Context, tx pgx.Tx, id uuid.UUID) (bool, error) {
	var anon bool
	err := tx.QueryRow(ctx, `SELECT is_anonymous FROM users WHERE id = $1`, id).Scan(&anon)
	if errors.Is(err, pgx.ErrNoRows) {
		return false, nil
	}
	return err == nil && !anon, err
}

// saveSubscription is SaveSubscription in tx. owned: the purchase was made for another
// signed-in account and was linked to it instead of the claimer.
func saveSubscription(ctx context.Context, tx pgx.Tx, sub Subscription, claimer, hint *uuid.UUID) (SaveResult, bool, error) {
	if sub.SignedAt.IsZero() {
		sub.SignedAt = unixEpoch
	}
	// Serialise every save of this chain, including the first one: the app's POST and
	// the store's notification arrive together at purchase time, and SELECT ... FOR
	// UPDATE locks nothing while the row does not exist yet.
	if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtextextended('subscription:' || $1 || ':' || $2, 0))`,
		sub.Platform, sub.OriginalID); err != nil {
		return SaveResult{}, false, err
	}
	var (
		exists       bool
		owned        bool
		owner        *uuid.UUID
		ownerAnon    bool
		storedAt     time.Time
		storedSigned time.Time
		storedSub    Subscription
		prevOwners   []uuid.UUID
	)
	err := tx.QueryRow(ctx, `
		SELECT s.user_id, COALESCE(u.is_anonymous, false), s.state_at, s.state_signed_at, s.product_id, s.status, s.expires_at, s.grace_until,
		       s.auto_renew, s.is_trial, s.revoked_at, s.environment, s.latest_txn_id, COALESCE(s.linked_id, '')
		FROM subscriptions s LEFT JOIN users u ON u.id = s.user_id
		WHERE s.platform = $1 AND s.original_id = $2
		FOR UPDATE OF s`, sub.Platform, sub.OriginalID).Scan(
		&owner, &ownerAnon, &storedAt, &storedSigned, &storedSub.ProductID, &storedSub.Status, &storedSub.ExpiresAt, &storedSub.GraceUntil,
		&storedSub.AutoRenew, &storedSub.IsTrial, &storedSub.RevokedAt, &storedSub.Environment, &storedSub.LatestTxnID, &storedSub.LinkedID)
	switch {
	case errors.Is(err, pgx.ErrNoRows):
	case err != nil:
		return SaveResult{}, false, err
	default:
		exists = true
	}
	// A Google upgrade / downgrade continues the chain of the token it replaced:
	// the new token belongs to whoever owned the old one.
	if !exists && sub.LinkedID != "" {
		var lo *uuid.UUID
		var la bool
		err := tx.QueryRow(ctx, `
			SELECT s.user_id, COALESCE(u.is_anonymous, false)
			FROM subscriptions s LEFT JOIN users u ON u.id = s.user_id
			WHERE s.platform = $1 AND s.original_id = $2`, sub.Platform, sub.LinkedID).Scan(&lo, &la)
		if err != nil && !errors.Is(err, pgx.ErrNoRows) {
			return SaveResult{}, false, err
		}
		owner, ownerAnon = lo, la
	}
	newOwner := owner
	switch {
	case claimer != nil && (owner == nil || *owner != *claimer):
		if owner != nil && !ownerAnon {
			return SaveResult{}, false, ErrPurchaseOwned
		}
		newOwner = claimer
		// The store says it was bought for another account: that account keeps it
		// unless it is a guest (merged into an account since) or gone.
		if hint != nil && *hint != *claimer {
			live, err := liveAccount(ctx, tx, *hint)
			if err != nil {
				return SaveResult{}, false, err
			}
			if live {
				newOwner, owned = hint, true
			}
		}
		if owner != nil && *owner != *newOwner {
			prevOwners = append(prevOwners, *owner) // a guest's purchase moves to the account that restored it
		}
	case owner == nil && hint != nil:
		var ok bool
		if err := tx.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM users WHERE id = $1)`, *hint).Scan(&ok); err != nil {
			return SaveResult{}, false, err
		}
		if ok {
			newOwner = hint
		}
	}

	stale := exists && older(sub.StateAt, sub.SignedAt, storedAt, storedSigned)
	// A payload from the device about the transaction already stored adds nothing the
	// store has not reported (refund, renewal preference, billing retry; the passing of
	// time is applied when reading): it may link the purchase, never change its state.
	// So only the store can reverse a refund, whatever the payload's signing time.
	if exists && sub.DeviceOnly && sub.LatestTxnID == storedSub.LatestTxnID {
		stale = true
	}
	if stale {
		storedSub.Platform, storedSub.OriginalID, storedSub.StateAt, storedSub.SignedAt = sub.Platform, sub.OriginalID, storedAt, storedSigned
		sub = storedSub
	}
	if _, err := tx.Exec(ctx, `
		INSERT INTO subscriptions (user_id, platform, original_id, product_id, status, expires_at, grace_until, auto_renew,
		                           is_trial, revoked_at, environment, latest_txn_id, linked_id, state_at, state_signed_at)
		VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, NULLIF($13, ''), $14, $15)
		ON CONFLICT (platform, original_id) DO UPDATE SET
			user_id = COALESCE(EXCLUDED.user_id, subscriptions.user_id), product_id = EXCLUDED.product_id, status = EXCLUDED.status,
			expires_at = EXCLUDED.expires_at, grace_until = EXCLUDED.grace_until, auto_renew = EXCLUDED.auto_renew,
			is_trial = EXCLUDED.is_trial, revoked_at = EXCLUDED.revoked_at, environment = EXCLUDED.environment,
			latest_txn_id = EXCLUDED.latest_txn_id, linked_id = EXCLUDED.linked_id, state_at = EXCLUDED.state_at,
			state_signed_at = EXCLUDED.state_signed_at, updated_at = now()`,
		newOwner, sub.Platform, sub.OriginalID, sub.ProductID, sub.Status, sub.ExpiresAt, sub.GraceUntil, sub.AutoRenew,
		sub.IsTrial, sub.RevokedAt, sub.Environment, sub.LatestTxnID, sub.LinkedID, sub.StateAt, sub.SignedAt); err != nil {
		return SaveResult{}, false, err
	}
	// The replaced Google token stops giving access by itself (the new one carries it).
	if !stale && sub.LinkedID != "" {
		var linkedOwner *uuid.UUID
		err := tx.QueryRow(ctx, `
			UPDATE subscriptions SET status = $3, auto_renew = false, updated_at = now()
			WHERE platform = $1 AND original_id = $2 AND status <> $3
			RETURNING user_id`, sub.Platform, sub.LinkedID, SubReplaced).Scan(&linkedOwner)
		if err != nil && !errors.Is(err, pgx.ErrNoRows) {
			return SaveResult{}, false, err
		}
		if linkedOwner != nil {
			prevOwners = append(prevOwners, *linkedOwner)
		}
	}
	for _, u := range prevOwners {
		if newOwner == nil || u != *newOwner {
			if _, err := recomputePremium(ctx, tx, u); err != nil {
				return SaveResult{}, false, err
			}
		}
	}
	res := SaveResult{Sub: sub, UserID: newOwner, Stale: stale}
	if newOwner != nil {
		until, err := recomputePremium(ctx, tx, *newOwner)
		if err != nil {
			return SaveResult{}, false, err
		}
		res.PremiumUntil = until
	}
	return res, owned, nil
}

// subscriptionEnd is the SQL form of Subscription.EntitledUntil.
const subscriptionEnd = `CASE
	WHEN status IN ('active', 'expired') THEN expires_at
	WHEN status = 'grace' THEN GREATEST(expires_at, grace_until)
	END`

// recomputePremium sets premium_until to the latest access end of the user's
// subscriptions (NULL when none gives access). Running it twice changes nothing.
func recomputePremium(ctx context.Context, tx pgx.Tx, user uuid.UUID) (*time.Time, error) {
	var until *time.Time
	err := tx.QueryRow(ctx, `
		UPDATE users SET premium_until = (SELECT max(`+subscriptionEnd+`) FROM subscriptions WHERE user_id = $1), updated_at = now()
		WHERE id = $1
		RETURNING premium_until`, user).Scan(&until)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, nil
	}
	return until, err
}

// RecomputePremium derives the user's premium_until from their subscriptions.
func (s *Store) RecomputePremium(ctx context.Context, user uuid.UUID) (*time.Time, error) {
	var until *time.Time
	err := s.Tx(ctx, func(tx pgx.Tx) error {
		var err error
		until, err = recomputePremium(ctx, tx, user)
		return err
	})
	return until, err
}

// SubscriptionOwner returns the account a stored subscription is linked to.
func (s *Store) SubscriptionOwner(ctx context.Context, platform, originalID string) (*uuid.UUID, error) {
	var owner *uuid.UUID
	err := s.db.QueryRow(ctx, `SELECT user_id FROM subscriptions WHERE platform = $1 AND original_id = $2`, platform, originalID).Scan(&owner)
	return owner, notFound(err)
}

// CurrentSubscription is the user's subscription with the latest access end (the
// one Profile and Settings describe), or ErrNotFound.
func (s *Store) CurrentSubscription(ctx context.Context, user uuid.UUID) (Subscription, error) {
	var sub Subscription
	err := s.db.QueryRow(ctx, `
		SELECT platform, original_id, product_id, status, expires_at, grace_until, auto_renew, is_trial, revoked_at, environment, state_at
		FROM subscriptions
		WHERE user_id = $1 AND status NOT IN ('replaced', 'pending')
		ORDER BY (`+subscriptionEnd+`) DESC NULLS LAST, state_at DESC
		LIMIT 1`, user).Scan(&sub.Platform, &sub.OriginalID, &sub.ProductID, &sub.Status, &sub.ExpiresAt, &sub.GraceUntil,
		&sub.AutoRenew, &sub.IsTrial, &sub.RevokedAt, &sub.Environment, &sub.StateAt)
	return sub.AsOf(time.Now()), notFound(err)
}

// PruneIAPNotifications deletes store notification records older than the stores' retry
// window (they only serve deduplication and a short audit trail).
func (s *Store) PruneIAPNotifications(ctx context.Context, before time.Time, limit int) (int64, error) {
	tag, err := s.db.Exec(ctx, `
		DELETE FROM iap_notifications WHERE ctid IN (
			SELECT ctid FROM iap_notifications WHERE received_at < $1 LIMIT $2)`, before, limit)
	return tag.RowsAffected(), err
}
