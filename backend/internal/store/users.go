package store

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"github.com/solotubeapp/solo-tube/backend/internal/ids"
)

// User is an account. Every app install gets one (anonymous first) via Firebase Auth.
type User struct {
	ID          uuid.UUID  `json:"id"`
	FirebaseUID string     `json:"-"`
	Email       *string    `json:"email"`
	DisplayName string     `json:"display_name"`
	PhotoURL    string     `json:"photo_url"`
	IsAnonymous bool       `json:"is_anonymous"`
	Providers   []string   `json:"providers"`
	NativeLang  string     `json:"native_lang"`
	Level       float32    `json:"level"`
	Topics      []int16    `json:"topics"`
	OnboardedAt *time.Time `json:"onboarded_at"`
	CreatedAt   time.Time  `json:"created_at"`
}

// Identity is what the auth layer knows about the caller from the verified token.
type Identity struct {
	FirebaseUID string
	Email       string
	Name        string
	Picture     string
	Anonymous   bool
	Provider    string
}

// UpsertUser creates the user on first sight and refreshes identity fields after that.
// An anonymous user that links Google/Apple keeps the same Firebase uid, so history stays.
func (s *Store) UpsertUser(ctx context.Context, id Identity) (uuid.UUID, error) {
	var email *string
	if id.Email != "" {
		email = &id.Email
	}
	var uid uuid.UUID
	err := s.Pool.QueryRow(ctx, `
		INSERT INTO users (id, firebase_uid, email, display_name, photo_url, is_anonymous, auth_providers)
		VALUES ($1, $2, $3, $4, $5, $6, CASE WHEN $7 = '' THEN '{}'::text[] ELSE ARRAY[$7] END)
		ON CONFLICT (firebase_uid) DO UPDATE SET
			email          = COALESCE(EXCLUDED.email, users.email),
			display_name   = CASE WHEN EXCLUDED.display_name <> '' THEN EXCLUDED.display_name ELSE users.display_name END,
			photo_url      = CASE WHEN EXCLUDED.photo_url <> '' THEN EXCLUDED.photo_url ELSE users.photo_url END,
			is_anonymous   = EXCLUDED.is_anonymous,
			auth_providers = CASE WHEN $7 = '' OR $7 = ANY(users.auth_providers) THEN users.auth_providers
			                      ELSE array_append(users.auth_providers, $7) END,
			last_seen_at   = now(),
			updated_at     = now(),
			deleted_at     = NULL
		RETURNING id`,
		ids.New(), id.FirebaseUID, email, id.Name, id.Picture, id.Anonymous, id.Provider).Scan(&uid)
	if err != nil && email != nil && IsUniqueViolation(err) {
		// The same verified email already belongs to an account made through another
		// sign-in method (e.g. email code first, Google later on another device, which
		// Firebase gives a different uid). The auth layer only passes verified emails,
		// so this is the same person: serve the existing account.
		err = s.Pool.QueryRow(ctx, `
			UPDATE users SET
				auth_providers = CASE WHEN $2 = '' OR $2 = ANY(auth_providers) THEN auth_providers
				                      ELSE array_append(auth_providers, $2) END,
				last_seen_at = now(), updated_at = now()
			WHERE email = $1 AND deleted_at IS NULL
			RETURNING id`, *email, id.Provider).Scan(&uid)
	}
	if err != nil {
		return uuid.Nil, fmt.Errorf("upsert user: %w", err)
	}
	return uid, nil
}

// ResolveUser returns the user of a verified identity, reading before writing: the row
// is only upserted (UpsertUser) when it is missing, when the token carries something new
// (email, name, picture, provider, guest status) or when last_seen_at is older than
// seenEvery. Most cache misses of the API are therefore a single indexed read.
func (s *Store) ResolveUser(ctx context.Context, id Identity, seenEvery time.Duration) (uuid.UUID, error) {
	var (
		uid       uuid.UUID
		email     *string
		name, pic string
		anon      bool
		providers []string
		seenAt    time.Time
	)
	err := s.Pool.QueryRow(ctx, `
		SELECT id, email, display_name, photo_url, is_anonymous, auth_providers, last_seen_at
		FROM users WHERE firebase_uid = $1 AND deleted_at IS NULL`, id.FirebaseUID).
		Scan(&uid, &email, &name, &pic, &anon, &providers, &seenAt)
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		return uuid.Nil, fmt.Errorf("resolve user: %w", err)
	}
	if err == nil && time.Since(seenAt) < seenEvery && anon == id.Anonymous &&
		(id.Email == "" || (email != nil && *email == id.Email)) &&
		(id.Name == "" || name == id.Name) && (id.Picture == "" || pic == id.Picture) &&
		(id.Provider == "" || slices.Contains(providers, id.Provider)) {
		return uid, nil
	}
	return s.UpsertUser(ctx, id)
}

// GetUser loads a user with their topics.
func (s *Store) GetUser(ctx context.Context, id uuid.UUID) (User, error) {
	var u User
	err := s.Pool.QueryRow(ctx, `
		SELECT u.id, u.firebase_uid, u.email, u.display_name, u.photo_url, u.is_anonymous, u.auth_providers,
		       u.native_lang, u.level, u.onboarded_at, u.created_at,
		       COALESCE((SELECT array_agg(topic_id ORDER BY topic_id) FROM user_topics WHERE user_id = u.id), '{}')
		FROM users u WHERE u.id = $1 AND u.deleted_at IS NULL`, id).Scan(
		&u.ID, &u.FirebaseUID, &u.Email, &u.DisplayName, &u.PhotoURL, &u.IsAnonymous, &u.Providers,
		&u.NativeLang, &u.Level, &u.OnboardedAt, &u.CreatedAt, &u.Topics)
	return u, notFound(err)
}

// ProfileUpdate holds optional profile changes.
type ProfileUpdate struct {
	NativeLang  *string
	Level       *float32
	Topics      []int16 // nil = unchanged
	DisplayName *string
	Onboarded   bool
}

// UpdateProfile applies a partial profile update atomically.
func (s *Store) UpdateProfile(ctx context.Context, id uuid.UUID, p ProfileUpdate) error {
	return s.Tx(ctx, func(tx pgx.Tx) error {
		tag, err := tx.Exec(ctx, `
			UPDATE users SET
				native_lang  = COALESCE($2, native_lang),
				level        = COALESCE($3, level),
				display_name = COALESCE($4, display_name),
				onboarded_at = CASE WHEN $5 AND onboarded_at IS NULL THEN now() ELSE onboarded_at END,
				updated_at   = now()
			WHERE id = $1 AND deleted_at IS NULL`, id, p.NativeLang, p.Level, p.DisplayName, p.Onboarded)
		if err != nil {
			return err
		}
		if tag.RowsAffected() == 0 {
			return ErrNotFound
		}
		if p.Topics != nil {
			if _, err := tx.Exec(ctx, `DELETE FROM user_topics WHERE user_id = $1`, id); err != nil {
				return err
			}
			if _, err := tx.Exec(ctx, `
				INSERT INTO user_topics (user_id, topic_id, weight)
				SELECT $1, t, 1 FROM unnest($2::smallint[]) AS t
				WHERE EXISTS (SELECT 1 FROM topics WHERE id = t AND retired_at IS NULL) -- retired topics are dropped
				ON CONFLICT DO NOTHING`, id, p.Topics); err != nil {
				return err
			}
		}
		return nil
	})
}

// AdjustLevel nudges the user's level by delta (clamped to ±0.25 per call and to 1..10).
func (s *Store) AdjustLevel(ctx context.Context, id uuid.UUID, delta float32) error {
	if delta > 0.25 {
		delta = 0.25
	}
	if delta < -0.25 {
		delta = -0.25
	}
	_, err := s.Pool.Exec(ctx, `UPDATE users SET level = LEAST(10, GREATEST(1, level + $2)), updated_at = now() WHERE id = $1`, id, delta)
	return err
}

// GetSettings returns the user's player/app settings document.
func (s *Store) GetSettings(ctx context.Context, id uuid.UUID) (json.RawMessage, error) {
	var raw json.RawMessage
	err := s.Pool.QueryRow(ctx, `SELECT settings FROM user_settings WHERE user_id = $1`, id).Scan(&raw)
	if err != nil {
		if err = notFound(err); err == ErrNotFound {
			return json.RawMessage(`{}`), nil
		}
		return nil, err
	}
	return raw, nil
}

// MergeSettings shallow-merges a JSON object into the stored settings.
func (s *Store) MergeSettings(ctx context.Context, id uuid.UUID, patch json.RawMessage) (json.RawMessage, error) {
	var out json.RawMessage
	err := s.Pool.QueryRow(ctx, `
		INSERT INTO user_settings (user_id, settings) VALUES ($1, $2)
		ON CONFLICT (user_id) DO UPDATE SET settings = user_settings.settings || EXCLUDED.settings, updated_at = now()
		RETURNING settings`, id, patch).Scan(&out)
	return out, err
}

// TouchDevice records the device the request came from (no install key).
func (s *Store) TouchDevice(ctx context.Context, user uuid.UUID, deviceID, platform, name, appVersion string) error {
	_, err := s.SeenDevice(ctx, user, deviceID, nil, platform, name, appVersion)
	return err
}

// SeenDevice records a request from deviceID holding the install key with keyHash
// (DeviceKeyHash; nil when the client sent none). The first key seen for a device is
// bound to it; ok=false means the device is bound to another key (or the request has
// none): the row is left untouched, so a copied id neither keeps a slot alive nor
// counts as that device. A new device row prunes the account's least recently used
// rows without a Premium slot past MaxDeviceRows (devices the learner removed from
// Premium go last, so they keep needing "Use Premium here").
func (s *Store) SeenDevice(ctx context.Context, user uuid.UUID, deviceID string, keyHash []byte, platform, name, appVersion string) (ok bool, err error) {
	var inserted bool
	err = s.Pool.QueryRow(ctx, `
		INSERT INTO user_devices (user_id, device_id, platform, device_name, app_version, key_hash)
		VALUES ($1, $2, $3, $4, $5, $6)
		ON CONFLICT (user_id, device_id) DO UPDATE SET
			platform = CASE WHEN EXCLUDED.platform <> '' THEN EXCLUDED.platform ELSE user_devices.platform END,
			app_version = CASE WHEN EXCLUDED.app_version <> '' THEN EXCLUDED.app_version ELSE user_devices.app_version END,
			device_name = CASE WHEN EXCLUDED.device_name <> '' THEN EXCLUDED.device_name ELSE user_devices.device_name END,
			key_hash = COALESCE(user_devices.key_hash, EXCLUDED.key_hash),
			last_seen_at = now()
		WHERE user_devices.key_hash IS NULL OR user_devices.key_hash = EXCLUDED.key_hash
		RETURNING xmax = 0`, user, deviceID, platform, name, appVersion, keyHash).Scan(&inserted)
	if errors.Is(err, pgx.ErrNoRows) {
		return false, nil
	}
	if err != nil || !inserted {
		return err == nil, err
	}
	_, err = s.Pool.Exec(ctx, `
		DELETE FROM user_devices WHERE user_id = $1 AND device_id IN (
			SELECT device_id FROM user_devices WHERE user_id = $1 AND premium_at IS NULL
			ORDER BY premium_removed_reason IS NOT DISTINCT FROM $3 DESC, last_seen_at DESC, device_id DESC OFFSET $2)`,
		user, MaxDeviceRows-MaxPremiumDevices, removedByUser)
	return true, err
}

// MergeUsers moves the history of an anonymous user into the signed-in account and
// deletes the anonymous one. Used when someone signs in on a device that already
// had a guest session under a different Firebase uid.
func (s *Store) MergeUsers(ctx context.Context, from, into uuid.UUID) error {
	if from == into {
		return nil
	}
	return s.Tx(ctx, func(tx pgx.Tx) error {
		// Words writers of both users wait for the merge (words.go lockWords: advisory
		// locks before row locks), so a guest's word saved meanwhile is either merged
		// or refused, never deleted with the guest.
		if err := lockWords(ctx, tx, from, into); err != nil {
			return err
		}
		var anon bool
		if err := tx.QueryRow(ctx, `SELECT is_anonymous FROM users WHERE id = $1 FOR UPDATE`, from).Scan(&anon); err != nil {
			return notFound(err)
		}
		if !anon {
			return fmt.Errorf("refusing to merge a non-anonymous account")
		}
		stmts := []string{
			`INSERT INTO follows (user_id, channel_id, created_at, muted_at) SELECT $2, channel_id, created_at, muted_at FROM follows WHERE user_id = $1 ON CONFLICT DO NOTHING`,
			// Search + notifications (wave 2): the guest's inbox and push settings come along.
			`INSERT INTO notifications (user_id, kind, channel_id, video_id, created_at, read_at, push_state, pushed_at)
			   SELECT $2, kind, channel_id, video_id, created_at, read_at, push_state, pushed_at FROM notifications WHERE user_id = $1
			   ON CONFLICT DO NOTHING`,
			`INSERT INTO notification_prefs (user_id, enabled, active_start_min, active_end_min, utc_offset_min)
			   SELECT $2, enabled, active_start_min, active_end_min, utc_offset_min FROM notification_prefs WHERE user_id = $1
			   ON CONFLICT DO NOTHING`,
			`INSERT INTO watch_progress (user_id, video_id, position_sec, watched_sec, completed, updated_at)
			   SELECT $2, video_id, position_sec, watched_sec, completed, updated_at FROM watch_progress WHERE user_id = $1
			   ON CONFLICT (user_id, video_id) DO UPDATE SET
			     position_sec = CASE WHEN EXCLUDED.updated_at > watch_progress.updated_at THEN EXCLUDED.position_sec ELSE watch_progress.position_sec END,
			     watched_sec = GREATEST(watch_progress.watched_sec, EXCLUDED.watched_sec),
			     completed = watch_progress.completed OR EXCLUDED.completed,
			     updated_at = GREATEST(watch_progress.updated_at, EXCLUDED.updated_at)`,
			`INSERT INTO video_feedback (user_id, video_id, type, created_at) SELECT $2, video_id, type, created_at FROM video_feedback WHERE user_id = $1 ON CONFLICT DO NOTHING`,
			`INSERT INTO user_topics (user_id, topic_id, weight) SELECT $2, topic_id, weight FROM user_topics WHERE user_id = $1
			   AND NOT EXISTS (SELECT 1 FROM user_topics WHERE user_id = $2) ON CONFLICT DO NOTHING`,
			`UPDATE users t SET level = f.level, native_lang = f.native_lang, onboarded_at = COALESCE(t.onboarded_at, f.onboarded_at)
			   FROM users f WHERE f.id = $1 AND t.id = $2 AND t.onboarded_at IS NULL`,
			`UPDATE events SET user_id = $2 WHERE user_id = $1 AND server_ts > now() - interval '90 days'`,
			// Dictation (wave 2): today's finished sentences keep counting toward the Free limit.
			`INSERT INTO dictation_log (user_id, day, item_key, correct, total, created_at)
			   SELECT $2, day, item_key, correct, total, created_at FROM dictation_log WHERE user_id = $1 ON CONFLICT DO NOTHING`,
			`INSERT INTO dictation_tz (user_id, offset_min, changed_at)
			   SELECT $2, offset_min, changed_at FROM dictation_tz WHERE user_id = $1 ON CONFLICT DO NOTHING`,
			// Clips (wave 2): saved clips follow the learner into the account.
			`INSERT INTO saved_clips (user_id, clip_id, created_at) SELECT $2, clip_id, created_at FROM saved_clips WHERE user_id = $1 ON CONFLICT DO NOTHING`,
			// Profile (wave 2): saved videos and the minutes-watched days come along.
			`INSERT INTO saved_videos (user_id, video_id, saved_at) SELECT $2, video_id, saved_at FROM saved_videos WHERE user_id = $1 ON CONFLICT DO NOTHING`,
			`INSERT INTO watch_days (user_id, day, watch_sec) SELECT $2, day, watch_sec FROM watch_days WHERE user_id = $1
			   ON CONFLICT (user_id, day) DO UPDATE SET watch_sec = watch_days.watch_sec + EXCLUDED.watch_sec`,
		}
		for _, q := range stmts {
			if _, err := tx.Exec(ctx, q, from, into); err != nil {
				return err
			}
		}
		// Wave 3: a store subscription bought as a guest belongs to the account now, and
		// so do the guest's bonus translations.
		var moved int64
		tag, err := tx.Exec(ctx, `UPDATE subscriptions SET user_id = $2, updated_at = now() WHERE user_id = $1`, from, into)
		if err != nil {
			return err
		}
		moved = tag.RowsAffected()
		if _, err := tx.Exec(ctx, `UPDATE users t SET bonus_translations = t.bonus_translations + f.bonus_translations
			FROM users f WHERE f.id = $1 AND t.id = $2`, from, into); err != nil {
			return err
		}
		var premiumUntil *time.Time
		if moved > 0 {
			if premiumUntil, err = recomputePremium(ctx, tx, into); err != nil {
				return err
			}
		} else if err := tx.QueryRow(ctx, `SELECT premium_until FROM users WHERE id = $1`, into).Scan(&premiumUntil); err != nil {
			return notFound(err)
		}
		// Wave 2: saved words, flashcard reviews and streak days (words.go). A Free
		// account's merged words are capped.
		limit := FreeSavedWords
		if premiumUntil != nil && premiumUntil.After(time.Now()) {
			limit = 0
		}
		if err := mergeLearnerState(ctx, tx, from, into, limit); err != nil {
			return err
		}
		_, err = tx.Exec(ctx, `DELETE FROM users WHERE id = $1`, from)
		return err
	})
}

// DeleteUser removes personal data. Behaviour events stay, with the user id removed,
// so recommendation training data is not broken (plan: account deletion).
func (s *Store) DeleteUser(ctx context.Context, id uuid.UUID) error {
	return s.Tx(ctx, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, `UPDATE events SET user_id = NULL, anon_id = 'deleted:' || md5($1::text) WHERE user_id = $1`, id); err != nil {
			return err
		}
		if _, err := tx.Exec(ctx, `UPDATE rec_requests SET user_id = NULL WHERE user_id = $1`, id); err != nil {
			return err
		}
		_, err := tx.Exec(ctx, `DELETE FROM users WHERE id = $1`, id)
		return err
	})
}

// UserIDByFirebaseUID looks up a user without creating one.
func (s *Store) UserIDByFirebaseUID(ctx context.Context, uid string) (uuid.UUID, error) {
	var id uuid.UUID
	err := s.Pool.QueryRow(ctx, `SELECT id FROM users WHERE firebase_uid = $1 AND deleted_at IS NULL`, uid).Scan(&id)
	return id, notFound(err)
}
