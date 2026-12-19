-- Wave 3 (growth): invite friends (referral) and short share links.
--
--  * users.bonus_translations: extra translations on top of the Free daily limit. The
--    translation-limit migration (00009) adds the same column; IF NOT EXISTS makes the
--    two migrations safe in either order. Only referral redemptions grant it here.
--  * referral_codes: one invite code per signed-in account, made on first use. The
--    counters are updated in the redemption transaction (the row lock serialises the
--    per-inviter cap), so the Invite screen never counts rows.
--  * referral_redemptions: at most one per account (invitee_id UNIQUE) and one per
--    device (device_id UNIQUE). Rows outlive deleted accounts (ids set to NULL), so a
--    deleted and re-created account on the same device cannot claim a second time.
--  * short_links: /s/<id> share links. target is what the app opens, preview is the
--    landing page / link preview text made by the server (never client text). A
--    creator gets the same link for the same target again (target_key). Clicks are
--    counted in Redis and added here in batches (one UPDATE per link per minute at
--    most), never one row per click.
--
-- Only new tables and a column with a constant default: quick on a live database.

-- +goose Up
ALTER TABLE users ADD COLUMN IF NOT EXISTS bonus_translations integer NOT NULL DEFAULT 0;

CREATE TABLE referral_codes (
    user_id    uuid PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    code       text NOT NULL UNIQUE CHECK (code ~ '^[A-Z0-9]{4,16}$'),
    joined     integer NOT NULL DEFAULT 0 CHECK (joined >= 0),    -- accounts that redeemed the code
    rewarded   integer NOT NULL DEFAULT 0 CHECK (rewarded >= 0),  -- of them, the ones that earned the inviter a bonus
    clicks     bigint NOT NULL DEFAULT 0,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE referral_redemptions (
    id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    invitee_id       uuid UNIQUE REFERENCES users(id) ON DELETE SET NULL,
    inviter_id       uuid REFERENCES users(id) ON DELETE SET NULL,
    code             text NOT NULL,
    device_id        text,
    invitee_bonus    integer NOT NULL,
    inviter_bonus    integer NOT NULL,
    created_at       timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX referral_redemptions_inviter_idx ON referral_redemptions (inviter_id, created_at DESC) WHERE inviter_id IS NOT NULL;
CREATE UNIQUE INDEX referral_redemptions_device_key ON referral_redemptions (device_id) WHERE device_id IS NOT NULL;

CREATE TABLE short_links (
    id            text PRIMARY KEY CHECK (id ~ '^[A-Za-z0-9]{6,16}$'),
    kind          text NOT NULL CHECK (kind IN ('video', 'sentence', 'clip', 'word', 'streak')),
    target        jsonb NOT NULL,
    preview       jsonb NOT NULL DEFAULT '{}'::jsonb,
    target_key    text NOT NULL,
    created_by    uuid REFERENCES users(id) ON DELETE SET NULL,
    clicks        bigint NOT NULL DEFAULT 0,
    last_click_at timestamptz,
    created_at    timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX short_links_creator_target_key ON short_links (created_by, target_key) WHERE created_by IS NOT NULL;

-- +goose Down
DROP TABLE short_links;
DROP TABLE referral_redemptions;
DROP TABLE referral_codes;
-- users.bonus_translations is left in place: 00009 owns it as well.
