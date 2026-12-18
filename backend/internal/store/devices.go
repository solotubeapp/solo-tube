package store

import (
	"context"
	"errors"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

// Premium device limit (wave 3). A Premium account uses Premium on at most
// MaxPremiumDevices devices (app installs or web browsers, each with its own
// generated device id). A device takes a slot the first time it is seen while the
// account is Premium and a slot is free; on a full account it stays Free until the
// learner removes another device. Learners can remove MaxDeviceRemovals devices per
// DeviceRemovalWindow; devices unused for DeviceInactiveAfter lose their slot.
// Free accounts have no device limit.

const (
	MaxPremiumDevices   = 3
	MaxDeviceRemovals   = 3
	DeviceRemovalWindow = 30 * 24 * time.Hour
	DeviceInactiveAfter = 60 * 24 * time.Hour
)

// Device states as the app sees them.
const (
	DeviceOK      = "ok"       // holds a Premium slot
	DeviceLimit   = "limit"    // Premium account, all slots taken by other devices
	DeviceRemoved = "removed"  // the learner removed this device from another one
	DeviceNone    = "none"     // no device id sent (old app): Premium is not given
	DeviceFree    = "free"     // the account is not Premium
	revokedByUser = "user"     // revoke_reason values
	revokedIdle   = "inactive" //
)

var (
	// ErrRemovalLimit means the account already removed MaxDeviceRemovals devices in the window.
	ErrRemovalLimit = errors.New("device removal limit reached")
	// ErrDeviceLimit means every Premium slot is taken.
	ErrDeviceLimit = errors.New("premium device limit reached")
)

// Access is what the caller's account and device may use right now.
type Access struct {
	AccountPremium bool       // the account has an active Premium period
	PremiumUntil   *time.Time // the account's period end (also when it has passed)
	Premium        bool       // Premium applies to this request (account + device slot)
	Device         string     // DeviceOK, DeviceLimit, DeviceRemoved, DeviceNone or DeviceFree
}

// DeviceAccess resolves Premium for a request from deviceID. A device of a Premium
// account that has no slot takes a free one, unless the learner removed it (it then
// needs ClaimDevice, so a removed device does not come straight back).
func (s *Store) DeviceAccess(ctx context.Context, user uuid.UUID, deviceID string, now time.Time) (Access, error) {
	var (
		until     *time.Time
		premiumAt *time.Time
		reason    *string
	)
	err := s.Pool.QueryRow(ctx, `
		SELECT u.premium_until, d.premium_at, d.revoke_reason
		FROM users u LEFT JOIN user_devices d ON d.user_id = u.id AND d.device_id = $2
		WHERE u.id = $1 AND u.deleted_at IS NULL`, user, deviceID).Scan(&until, &premiumAt, &reason)
	if err != nil {
		return Access{}, notFound(err)
	}
	a := Access{PremiumUntil: until, AccountPremium: until != nil && until.After(now)}
	switch {
	case !a.AccountPremium:
		a.Device = DeviceFree
	case deviceID == "":
		a.Device = DeviceNone
	case premiumAt != nil:
		a.Device, a.Premium = DeviceOK, true
	case reason != nil && *reason == revokedByUser:
		a.Device = DeviceRemoved
	default:
		switch err := s.claimSlot(ctx, user, deviceID, false); {
		case err == nil:
			a.Device, a.Premium = DeviceOK, true
		case errors.Is(err, ErrDeviceLimit):
			a.Device = DeviceLimit
		default:
			return Access{}, err
		}
	}
	return a, nil
}

// ClaimDevice gives deviceID a Premium slot if one is free (a removed device coming
// back, "Use Premium on this device"). ErrDeviceLimit when all are taken.
func (s *Store) ClaimDevice(ctx context.Context, user uuid.UUID, deviceID string) error {
	return s.claimSlot(ctx, user, deviceID, true)
}

func (s *Store) claimSlot(ctx context.Context, user uuid.UUID, deviceID string, removedToo bool) error {
	return s.Tx(ctx, func(tx pgx.Tx) error {
		return claimSlotTx(ctx, tx, user, deviceID, removedToo)
	})
}

func claimSlotTx(ctx context.Context, tx pgx.Tx, user uuid.UUID, deviceID string, removedToo bool) error {
	// The account row lock serialises slot changes of one account, so two new devices
	// cannot both take the last slot.
	if _, err := tx.Exec(ctx, `SELECT 1 FROM users WHERE id = $1 FOR UPDATE`, user); err != nil {
		return err
	}
	var held bool
	var reason *string
	err := tx.QueryRow(ctx, `SELECT premium_at IS NOT NULL, revoke_reason FROM user_devices WHERE user_id = $1 AND device_id = $2`,
		user, deviceID).Scan(&held, &reason)
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		return err
	}
	if held {
		return nil
	}
	if !removedToo && reason != nil && *reason == revokedByUser {
		return ErrDeviceLimit
	}
	var n int
	if err := tx.QueryRow(ctx, `SELECT count(*) FROM user_devices WHERE user_id = $1 AND premium_at IS NOT NULL`, user).Scan(&n); err != nil {
		return err
	}
	if n >= MaxPremiumDevices {
		return ErrDeviceLimit
	}
	_, err = tx.Exec(ctx, `
		INSERT INTO user_devices (user_id, device_id, premium_at) VALUES ($1, $2, now())
		ON CONFLICT (user_id, device_id) DO UPDATE SET premium_at = now(), revoked_at = NULL, revoke_reason = NULL, last_seen_at = now()`,
		user, deviceID)
	return err
}

// Device is one of an account's Premium devices.
type Device struct {
	ID         string    `json:"id"`
	Platform   string    `json:"platform"`
	Name       string    `json:"name"`
	AppVersion string    `json:"app_version"`
	LastSeenAt time.Time `json:"last_seen_at"`
	PremiumAt  time.Time `json:"premium_at"`
}

// PremiumDevices lists the devices holding a Premium slot, most recently used first.
func (s *Store) PremiumDevices(ctx context.Context, user uuid.UUID) ([]Device, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT device_id, platform, device_name, app_version, last_seen_at, premium_at
		FROM user_devices WHERE user_id = $1 AND premium_at IS NOT NULL
		ORDER BY last_seen_at DESC, device_id`, user)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (Device, error) {
		var d Device
		err := r.Scan(&d.ID, &d.Platform, &d.Name, &d.AppVersion, &d.LastSeenAt, &d.PremiumAt)
		return d, err
	})
}

// DeviceRemovalsLeft is how many devices the account may still remove in the window.
func (s *Store) DeviceRemovalsLeft(ctx context.Context, user uuid.UUID, now time.Time) (int, error) {
	var n int
	err := s.Pool.QueryRow(ctx, `SELECT count(*) FROM device_removals WHERE user_id = $1 AND removed_at > $2`,
		user, now.Add(-DeviceRemovalWindow)).Scan(&n)
	return max(0, MaxDeviceRemovals-n), err
}

// RemoveDevice takes the Premium slot from deviceID (it becomes Free at its next
// request) and, when claimFor is set, gives the freed slot to that device in the same
// transaction (the DeviceLimit screen). ErrNotFound if deviceID holds no slot,
// ErrRemovalLimit past MaxDeviceRemovals in DeviceRemovalWindow.
func (s *Store) RemoveDevice(ctx context.Context, user uuid.UUID, deviceID, claimFor string, now time.Time) error {
	return s.Tx(ctx, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, `SELECT 1 FROM users WHERE id = $1 FOR UPDATE`, user); err != nil {
			return err
		}
		var n int
		if err := tx.QueryRow(ctx, `SELECT count(*) FROM device_removals WHERE user_id = $1 AND removed_at > $2`,
			user, now.Add(-DeviceRemovalWindow)).Scan(&n); err != nil {
			return err
		}
		if n >= MaxDeviceRemovals {
			return ErrRemovalLimit
		}
		tag, err := tx.Exec(ctx, `
			UPDATE user_devices SET premium_at = NULL, revoked_at = $3, revoke_reason = $4
			WHERE user_id = $1 AND device_id = $2 AND premium_at IS NOT NULL`, user, deviceID, now, revokedByUser)
		if err != nil {
			return err
		}
		if tag.RowsAffected() == 0 {
			return ErrNotFound
		}
		if _, err := tx.Exec(ctx, `INSERT INTO device_removals (user_id, device_id, removed_at) VALUES ($1, $2, $3)`, user, deviceID, now); err != nil {
			return err
		}
		if claimFor != "" {
			return claimSlotTx(ctx, tx, user, claimFor, true)
		}
		return nil
	})
}

// ExpireInactiveDevices frees the slots of devices unused since before, at most limit
// per call (the hourly maintenance runs it until done). Such a device takes a slot
// again by itself when it comes back and one is free.
func (s *Store) ExpireInactiveDevices(ctx context.Context, before time.Time, limit int) (int64, error) {
	tag, err := s.Pool.Exec(ctx, `
		UPDATE user_devices SET premium_at = NULL, revoked_at = now(), revoke_reason = $3
		WHERE (user_id, device_id) IN (
			SELECT user_id, device_id FROM user_devices
			WHERE premium_at IS NOT NULL AND last_seen_at < $1
			LIMIT $2 FOR UPDATE SKIP LOCKED)`, before, limit, revokedIdle)
	return tag.RowsAffected(), err
}

// PruneDeviceRemovals deletes removal records older than the window.
func (s *Store) PruneDeviceRemovals(ctx context.Context, now time.Time) error {
	_, err := s.Pool.Exec(ctx, `DELETE FROM device_removals WHERE removed_at < $1`, now.Add(-DeviceRemovalWindow))
	return err
}

// BonusTranslations is the account's balance of extra translations (referrals).
func (s *Store) BonusTranslations(ctx context.Context, user uuid.UUID) (int, error) {
	var n int
	err := s.Pool.QueryRow(ctx, `SELECT bonus_translations FROM users WHERE id = $1`, user).Scan(&n)
	return n, notFound(err)
}

// SpendBonusTranslation uses one bonus translation; false when there is none left.
func (s *Store) SpendBonusTranslation(ctx context.Context, user uuid.UUID) (bool, error) {
	tag, err := s.Pool.Exec(ctx, `UPDATE users SET bonus_translations = bonus_translations - 1 WHERE id = $1 AND bonus_translations > 0`, user)
	return err == nil && tag.RowsAffected() == 1, err
}

// AddBonusTranslations credits extra translations (referral rewards).
func (s *Store) AddBonusTranslations(ctx context.Context, user uuid.UUID, n int) error {
	_, err := s.Pool.Exec(ctx, `UPDATE users SET bonus_translations = bonus_translations + $2 WHERE id = $1`, user, n)
	return err
}
