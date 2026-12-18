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
--    revoked_at / revoke_reason (from 00001) record a slot removed by the learner
--    ('user') or by the 60-day inactivity sweep ('inactive').
--  * device_removals: learner removals, limited to 3 per 30 days.
--
-- Only new tables and nullable / defaulted columns, so it is quick on a live database.

-- +goose Up

ALTER TABLE users ADD COLUMN bonus_translations integer NOT NULL DEFAULT 0 CHECK (bonus_translations >= 0);

CREATE TABLE subscriptions (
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
CREATE INDEX subscriptions_user_idx ON subscriptions (user_id) WHERE user_id IS NOT NULL;

CREATE TABLE iap_notifications (
    platform    text NOT NULL,
    id          text NOT NULL,                -- notificationUUID / Pub/Sub messageId
    kind        text NOT NULL DEFAULT '',
    original_id text NOT NULL DEFAULT '',
    received_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (platform, id)
);
CREATE INDEX iap_notifications_received_idx ON iap_notifications (received_at);

ALTER TABLE user_devices ADD COLUMN premium_at timestamptz;
-- Slot holders of an account, and the 60-day sweep's scan.
CREATE INDEX user_devices_premium_idx ON user_devices (user_id) WHERE premium_at IS NOT NULL;
CREATE INDEX user_devices_premium_seen_idx ON user_devices (last_seen_at) WHERE premium_at IS NOT NULL;

CREATE TABLE device_removals (
    user_id    uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    device_id  text NOT NULL,
    removed_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, removed_at, device_id)
);

-- +goose Down
DROP TABLE IF EXISTS device_removals;
DROP INDEX IF EXISTS user_devices_premium_seen_idx;
DROP INDEX IF EXISTS user_devices_premium_idx;
ALTER TABLE user_devices DROP COLUMN IF EXISTS premium_at;
DROP TABLE IF EXISTS iap_notifications, subscriptions;
ALTER TABLE users DROP COLUMN IF EXISTS bonus_translations;
