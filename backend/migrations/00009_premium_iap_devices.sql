-- +goose NO TRANSACTION
--
-- Wave 3: Premium through In-App Purchase, Free limits, Premium device limit.
--
--  * subscriptions: one row per store subscription chain (Apple originalTransactionId,
--    Google purchase token), verified by the server from the store. users.premium_until
--    is recomputed from them (store.RecomputePremium), so replays and out-of-order
--    store notifications converge on the same answer.
--  * iap_notifications: App Store Server Notifications V2 and Google RTDN messages
--    already processed (deduplication + audit trail).
--  * users.bonus_translations: extra tap-translations on top of the Free daily 20
--    (referral rewards add to it; using translations past the daily 20 spends it).
--  * user_devices.premium_at: the device holds one of the account's 3 Premium slots.
--    00013 records a slot removed by the learner or by the 60-day inactivity sweep in
--    its own columns (premium_removed_at / _reason), apart from the push columns.
--  * device_removals: learner removals, limited to 3 per 30 days.
--
-- Safe on a live database: runs outside a transaction so the indexes on user_devices
-- are built CONCURRENTLY (writes from TouchDevice and push-token updates never wait);
-- the users CHECK is added NOT VALID (no table scan under ACCESS EXCLUSIVE) and
-- validated by a separate statement that only takes SHARE UPDATE EXCLUSIVE; the two
-- ALTERs on hot tables give up after lock_timeout instead of queueing all traffic
-- behind a long query (run the migration again). Every statement is idempotent, and an
-- index a failed concurrent build left INVALID is dropped and built again.

-- +goose Up

-- +goose StatementBegin
BEGIN;
SET LOCAL lock_timeout = '5s';
ALTER TABLE users ADD COLUMN IF NOT EXISTS bonus_translations integer NOT NULL DEFAULT 0;
COMMIT;
-- +goose StatementEnd
-- +goose StatementBegin
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'users_bonus_translations_check'
                   AND conrelid = 'users'::regclass) THEN
        SET LOCAL lock_timeout = '5s';
        ALTER TABLE users ADD CONSTRAINT users_bonus_translations_check CHECK (bonus_translations >= 0) NOT VALID;
    END IF;
END $$;
-- +goose StatementEnd
ALTER TABLE users VALIDATE CONSTRAINT users_bonus_translations_check;

CREATE TABLE IF NOT EXISTS subscriptions (
    id               bigserial PRIMARY KEY,
    user_id          uuid REFERENCES users(id) ON DELETE SET NULL,
    platform         text NOT NULL CHECK (platform IN ('apple', 'google')),
    -- Apple: originalTransactionId. Google: the purchase token of this chain link.
    original_id      text NOT NULL CHECK (length(original_id) BETWEEN 1 AND 512),
    product_id       text NOT NULL,
    -- active | grace | billing_retry | on_hold | paused | expired | revoked | replaced | pending
    status           text NOT NULL,
    expires_at       timestamptz,
    grace_until      timestamptz,
    auto_renew       boolean NOT NULL DEFAULT false,
    is_trial         boolean NOT NULL DEFAULT false,
    revoked_at       timestamptz,
    environment      text NOT NULL DEFAULT 'production',
    latest_txn_id    text NOT NULL DEFAULT '',
    -- Google: the token this purchase replaced (upgrade / downgrade / resubscribe).
    linked_id        text,
    -- Store time of the state stored here: older events never overwrite newer state.
    state_at         timestamptz NOT NULL,
    created_at       timestamptz NOT NULL DEFAULT now(),
    updated_at       timestamptz NOT NULL DEFAULT now(),
    UNIQUE (platform, original_id)
);
CREATE INDEX IF NOT EXISTS subscriptions_user_idx ON subscriptions (user_id) WHERE user_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS iap_notifications (
    platform    text NOT NULL,
    id          text NOT NULL,                -- notificationUUID / Pub/Sub messageId
    kind        text NOT NULL DEFAULT '',
    original_id text NOT NULL DEFAULT '',
    received_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (platform, id)
);
CREATE INDEX IF NOT EXISTS iap_notifications_received_idx ON iap_notifications (received_at);

-- +goose StatementBegin
BEGIN;
SET LOCAL lock_timeout = '5s';
ALTER TABLE user_devices ADD COLUMN IF NOT EXISTS premium_at timestamptz;
COMMIT;
-- +goose StatementEnd

CREATE TABLE IF NOT EXISTS device_removals (
    user_id    uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    device_id  text NOT NULL,
    removed_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, removed_at, device_id)
);

-- A concurrent build that failed leaves an INVALID index, which IF NOT EXISTS would
-- keep: drop those first so a re-run builds them again.
-- +goose StatementBegin
DO $$
DECLARE
    r record;
BEGIN
    FOR r IN SELECT c.relname FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
             WHERE NOT i.indisvalid AND c.relnamespace = current_schema()::regnamespace
               AND c.relname IN ('user_devices_premium_idx', 'user_devices_premium_seen_idx')
    LOOP
        EXECUTE format('DROP INDEX %I', r.relname);
    END LOOP;
END $$;
-- +goose StatementEnd

-- Slot holders of an account, and the 60-day sweep's scan.
CREATE INDEX CONCURRENTLY IF NOT EXISTS user_devices_premium_idx ON user_devices (user_id) WHERE premium_at IS NOT NULL;
CREATE INDEX CONCURRENTLY IF NOT EXISTS user_devices_premium_seen_idx ON user_devices (last_seen_at) WHERE premium_at IS NOT NULL;

-- +goose Down
DROP TABLE IF EXISTS device_removals;
DROP INDEX CONCURRENTLY IF EXISTS user_devices_premium_seen_idx;
DROP INDEX CONCURRENTLY IF EXISTS user_devices_premium_idx;
ALTER TABLE user_devices DROP COLUMN IF EXISTS premium_at;
DROP TABLE IF EXISTS iap_notifications, subscriptions;
ALTER TABLE users DROP COLUMN IF EXISTS bonus_translations;
