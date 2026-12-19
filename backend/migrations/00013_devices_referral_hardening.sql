-- +goose NO TRANSACTION
--
-- Wave 3 hardening (independent review): Premium devices and invite rewards.
--
--  * user_devices.premium_removed_at / premium_removed_reason: a Premium slot taken
--    away by the learner ('user') or by the 60-day inactivity sweep ('inactive'). Kept
--    apart from revoked_at / revoke_reason (00001), which decide push delivery: a
--    device without Premium is still a valid install that gets notifications, and a
--    push-token refresh never brings a removed slot back.
--  * user_devices.key_hash: SHA-256 of the install's secret device key (X-Device-Key),
--    bound the first time the install is seen. A request that names the device id
--    without the matching key is treated as coming from no device, so a copied id does
--    not carry the slot (or its last-seen time) to another browser or client.
--  * referral_codes.pending / referral_redemptions.inviter_paid_at: the inviter's +100
--    is paid once the friend has really used the app (store.ReleaseReferralRewards);
--    until then the redemption is pending. ip_hash: a hash of the claiming IP, for the
--    one-reward-per-IP-per-day rule (never the IP itself), cleared after two days.
--
-- Runs outside a transaction: ALTERs give up after lock_timeout instead of queueing all
-- traffic behind a long query (run the migration again), the CHECK is added NOT VALID
-- and validated separately, and the index is built CONCURRENTLY. Every statement is
-- idempotent. New columns are nullable or have a constant default: no table rewrite.

-- +goose Up

-- +goose StatementBegin
BEGIN;
SET LOCAL lock_timeout = '5s';
ALTER TABLE user_devices
    ADD COLUMN IF NOT EXISTS premium_removed_at timestamptz,
    ADD COLUMN IF NOT EXISTS premium_removed_reason text,
    ADD COLUMN IF NOT EXISTS key_hash bytea;
COMMIT;
-- +goose StatementEnd

-- No data to move: 00009 was never released, so no device has a removal recorded in
-- the push columns (a full scan of user_devices here would be wasted work).

-- +goose StatementBegin
BEGIN;
SET LOCAL lock_timeout = '5s';
ALTER TABLE referral_codes ADD COLUMN IF NOT EXISTS pending integer NOT NULL DEFAULT 0;
ALTER TABLE referral_redemptions
    ADD COLUMN IF NOT EXISTS inviter_paid_at timestamptz,
    ADD COLUMN IF NOT EXISTS ip_hash bytea;
COMMIT;
-- +goose StatementEnd

-- +goose StatementBegin
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'referral_codes_pending_check'
                   AND conrelid = 'referral_codes'::regclass) THEN
        SET LOCAL lock_timeout = '5s';
        ALTER TABLE referral_codes ADD CONSTRAINT referral_codes_pending_check CHECK (pending >= 0) NOT VALID;
    END IF;
END $$;
-- +goose StatementEnd
ALTER TABLE referral_codes VALIDATE CONSTRAINT referral_codes_pending_check;

-- Redemptions made before this migration were paid at once.
UPDATE referral_redemptions SET inviter_paid_at = created_at WHERE inviter_bonus > 0 AND inviter_paid_at IS NULL;

-- An earlier build of 00011 added this duplicate of channels_handle_key.
DROP INDEX CONCURRENTLY IF EXISTS channels_handle_lower_idx;

-- +goose StatementBegin
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
               WHERE NOT i.indisvalid AND c.relnamespace = current_schema()::regnamespace
                 AND c.relname = 'referral_redemptions_pending_idx') THEN
        DROP INDEX referral_redemptions_pending_idx;
    END IF;
    IF EXISTS (SELECT 1 FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
               WHERE NOT i.indisvalid AND c.relnamespace = current_schema()::regnamespace
                 AND c.relname = 'referral_redemptions_ip_idx') THEN
        DROP INDEX referral_redemptions_ip_idx;
    END IF;
END $$;
-- +goose StatementEnd

-- Pending inviter rewards, oldest first (the hourly release job).
CREATE INDEX CONCURRENTLY IF NOT EXISTS referral_redemptions_pending_idx ON referral_redemptions (created_at)
    WHERE inviter_bonus > 0 AND inviter_paid_at IS NULL;
-- Claims whose IP hash is still kept (cleared after two days).
CREATE INDEX CONCURRENTLY IF NOT EXISTS referral_redemptions_ip_idx ON referral_redemptions (created_at)
    WHERE ip_hash IS NOT NULL;

-- +goose Down
DROP INDEX CONCURRENTLY IF EXISTS referral_redemptions_ip_idx;
DROP INDEX CONCURRENTLY IF EXISTS referral_redemptions_pending_idx;
ALTER TABLE referral_redemptions DROP COLUMN IF EXISTS ip_hash, DROP COLUMN IF EXISTS inviter_paid_at;
ALTER TABLE referral_codes DROP COLUMN IF EXISTS pending;
ALTER TABLE user_devices DROP COLUMN IF EXISTS key_hash, DROP COLUMN IF EXISTS premium_removed_reason,
    DROP COLUMN IF EXISTS premium_removed_at;
