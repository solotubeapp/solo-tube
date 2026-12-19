-- +goose NO TRANSACTION
--
-- Wave 3: seasonal themes, channel vote and "video unavailable" reports.
--
--  * seasonal_config: one row of admin switches for GET /v1/config/theme (kill switch,
--    effects switch, a forced pack). The packs themselves and their date windows live
--    in code (internal/seasonal); only the switches and curated playlists are data.
--  * seasonal_playlist_items: the curated videos of a pack's themed playlist (Home row).
--  * channel_suggestions / channel_votes / channel_vote_quota / channel_vote_tallies:
--    Profile > Channel vote. A learner suggests a YouTube channel; every week each
--    signed-in learner has up to 3 votes. Weeks start on Monday 00:00 Asia/Ho_Chi_Minh
--    and are stored as that Monday's date. Tallies are counters kept in step with the
--    votes in the same transaction, so the leaderboard never counts votes.
--  * video_unavailable_reports: the app reports a video YouTube refuses to play; the
--    hourly metadata refresh rechecks it first and hides it when it is gone.
--
-- Runs outside a transaction so the index on an existing table (video_tags) is built
-- CONCURRENTLY. Every statement is idempotent.

-- +goose Up

CREATE TABLE IF NOT EXISTS seasonal_config (
    id              boolean PRIMARY KEY DEFAULT true CHECK (id),
    enabled         boolean NOT NULL DEFAULT true,  -- false = kill switch: no pack anywhere
    effects_enabled boolean NOT NULL DEFAULT true,  -- false = packs keep colors/art, no animations
    force_pack      text,                           -- admin override (a pack id), NULL = by date
    force_until     timestamptz,                    -- override end, NULL = until cleared
    updated_at      timestamptz NOT NULL DEFAULT now()
);
INSERT INTO seasonal_config (id) VALUES (true) ON CONFLICT DO NOTHING;

CREATE TABLE IF NOT EXISTS seasonal_playlist_items (
    pack_id  text NOT NULL,
    video_id text NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
    position integer NOT NULL DEFAULT 0,
    added_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (pack_id, video_id)
);
CREATE INDEX IF NOT EXISTS seasonal_playlist_order_idx ON seasonal_playlist_items (pack_id, position, added_at);

-- A concurrent build that failed leaves an INVALID index, which IF NOT EXISTS would
-- keep: drop it first so a re-run builds it again.
-- +goose StatementBegin
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
               WHERE NOT i.indisvalid AND c.relnamespace = current_schema()::regnamespace
                 AND c.relname = 'video_tags_tag_idx') THEN
        DROP INDEX video_tags_tag_idx;
    END IF;
END $$;
-- +goose StatementEnd

-- The tag fallback of a themed playlist reads videos by tag.
CREATE INDEX CONCURRENTLY IF NOT EXISTS video_tags_tag_idx ON video_tags (tag_id, weight DESC);

-- ---------------------------------------------------------------- channel vote

CREATE TABLE IF NOT EXISTS channel_suggestions (
    id            bigserial PRIMARY KEY,
    -- Normalised key: "id:UC..." once resolved, else "@handle" or the cleaned link.
    ref           text NOT NULL UNIQUE,
    input         text NOT NULL,                  -- what the learner pasted
    channel_id    text,                           -- YouTube channel id when known
    handle        text NOT NULL DEFAULT '',
    title         text NOT NULL DEFAULT '',
    thumbnail_url text NOT NULL DEFAULT '',
    subscribers   bigint NOT NULL DEFAULT 0,
    topic_id      smallint REFERENCES topics(id),
    level_label   text NOT NULL DEFAULT '',       -- e.g. "A2–B1", set by an admin
    status        text NOT NULL DEFAULT 'pending_review'
                  CHECK (status IN ('pending_review', 'open', 'rejected', 'won')),
    status_reason text NOT NULL DEFAULT '',
    suggested_by  uuid REFERENCES users(id) ON DELETE SET NULL,
    won_week      date,
    created_at    timestamptz NOT NULL DEFAULT now(),
    decided_at    timestamptz
);
CREATE UNIQUE INDEX IF NOT EXISTS channel_suggestions_channel_key ON channel_suggestions (channel_id) WHERE channel_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS channel_suggestions_open_idx ON channel_suggestions (created_at DESC) WHERE status = 'open';
CREATE INDEX IF NOT EXISTS channel_suggestions_pending_idx ON channel_suggestions (created_at) WHERE status = 'pending_review';
CREATE INDEX IF NOT EXISTS channel_suggestions_won_idx ON channel_suggestions (decided_at DESC) WHERE status = 'won';
CREATE INDEX IF NOT EXISTS channel_suggestions_user_idx ON channel_suggestions (suggested_by, created_at DESC);

CREATE TABLE IF NOT EXISTS channel_votes (
    week          date NOT NULL,
    user_id       uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    suggestion_id bigint NOT NULL REFERENCES channel_suggestions(id) ON DELETE CASCADE,
    created_at    timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (week, user_id, suggestion_id)
);

-- Votes used per learner per week. Its row lock serialises one learner's concurrent
-- votes, so the weekly limit holds under any concurrency.
CREATE TABLE IF NOT EXISTS channel_vote_quota (
    week    date NOT NULL,
    user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    used    integer NOT NULL DEFAULT 0 CHECK (used >= 0),
    PRIMARY KEY (week, user_id)
);

CREATE TABLE IF NOT EXISTS channel_vote_tallies (
    week          date NOT NULL,
    suggestion_id bigint NOT NULL REFERENCES channel_suggestions(id) ON DELETE CASCADE,
    votes         integer NOT NULL DEFAULT 0 CHECK (votes >= 0),
    PRIMARY KEY (week, suggestion_id)
);
CREATE INDEX IF NOT EXISTS channel_vote_tallies_rank_idx ON channel_vote_tallies (week, votes DESC, suggestion_id);

-- The "already in Solo Tube" check for a pasted @handle uses channels_handle_key
-- (00001, unique on lower(handle)): no index of its own.

-- ---------------------------------------------------------------- unavailable videos

CREATE TABLE IF NOT EXISTS video_unavailable_reports (
    video_id   text NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
    user_id    uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    reason     text NOT NULL CHECK (reason IN ('removed', 'private', 'embed_disabled', 'region', 'unknown')),
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (video_id, user_id)
);

-- +goose Down
DROP TABLE IF EXISTS video_unavailable_reports;
DROP TABLE IF EXISTS channel_vote_tallies;
DROP TABLE IF EXISTS channel_vote_quota;
DROP TABLE IF EXISTS channel_votes;
DROP TABLE IF EXISTS channel_suggestions;
DROP INDEX CONCURRENTLY IF EXISTS video_tags_tag_idx;
DROP TABLE IF EXISTS seasonal_playlist_items;
DROP TABLE IF EXISTS seasonal_config;
