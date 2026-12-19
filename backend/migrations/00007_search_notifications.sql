-- +goose NO TRANSACTION
--
-- Wave 2: search and new-video notifications.
--
-- This migration runs outside a transaction so that the indexes on big, live tables
-- (channels, follows, user_devices, videos) are built CONCURRENTLY, without blocking
-- writes. Every statement is idempotent: if one fails, fixing the cause and running the
-- migration again completes it (an index a failed concurrent build left INVALID is
-- dropped and built again). Nothing here rewrites a table: new columns are nullable
-- without a default, and the search documents of videos that already exist are built
-- by a batched, resumable job (maintenance_jobs below), not in this migration.

-- +goose Up

-- ---------------------------------------------------------------- search
-- English stemming with accents folded ("café" finds "cafe", "Hà Nội" finds "ha noi").
CREATE EXTENSION IF NOT EXISTS unaccent;

-- +goose StatementBegin
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_ts_config
                   WHERE cfgname = 'english_unaccent' AND cfgnamespace = current_schema()::regnamespace) THEN
        CREATE TEXT SEARCH CONFIGURATION english_unaccent (COPY = english);
        ALTER TEXT SEARCH CONFIGURATION english_unaccent
            ALTER MAPPING FOR hword, hword_part, word WITH unaccent, english_stem;
    END IF;
END $$;
-- +goose StatementEnd

-- Channels: title and handle rank first, the "about" text last. Kept up to date by a
-- trigger (a STORED generated column would rewrite the whole table under an exclusive lock).
ALTER TABLE channels ADD COLUMN IF NOT EXISTS search_doc tsvector;

-- +goose StatementBegin
CREATE OR REPLACE FUNCTION channel_search_doc(title text, handle text, description text) RETURNS tsvector
LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
    SELECT setweight(to_tsvector('english_unaccent', title), 'A') ||
           setweight(to_tsvector('english_unaccent', coalesce(handle, '')), 'A') ||
           setweight(to_tsvector('english_unaccent', left(description, 1000)), 'C')
$$;
-- +goose StatementEnd

-- +goose StatementBegin
CREATE OR REPLACE FUNCTION channels_search_doc_trigger() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    NEW.search_doc := channel_search_doc(NEW.title, NEW.handle, NEW.description);
    RETURN NEW;
END;
$$;
-- +goose StatementEnd

CREATE OR REPLACE TRIGGER channels_search_doc BEFORE INSERT OR UPDATE OF title, handle, description ON channels
    FOR EACH ROW EXECUTE FUNCTION channels_search_doc_trigger();

-- Existing channels: the catalog is a curated list (thousands of rows), one quick pass.
UPDATE channels SET search_doc = channel_search_doc(title, handle, description) WHERE search_doc IS NULL;

-- One search document per video. It spans three tables (video, channel, English
-- subtitles), so it is kept up to date by triggers instead of a generated column.
-- Metadata and transcript are separate vectors: metadata decides most of the rank and
-- stays small, while the transcript only widens recall. A row, once it exists, always
-- has both (the backfill job relies on that).
CREATE TABLE IF NOT EXISTS video_search (
    video_id       text PRIMARY KEY REFERENCES videos(id) ON DELETE CASCADE,
    meta_doc       tsvector NOT NULL,                       -- title (A), channel (B), description (C)
    transcript_doc tsvector NOT NULL DEFAULT ''::tsvector,  -- English subtitles (D)
    updated_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS video_search_meta_idx ON video_search USING gin (meta_doc);
CREATE INDEX IF NOT EXISTS video_search_transcript_idx ON video_search USING gin (transcript_doc);

-- +goose StatementBegin
CREATE OR REPLACE FUNCTION video_search_meta(vid text) RETURNS tsvector LANGUAGE sql STABLE AS $$
    SELECT setweight(to_tsvector('english_unaccent', v.title), 'A') ||
           setweight(to_tsvector('english_unaccent', c.title), 'B') ||
           setweight(to_tsvector('english_unaccent', left(v.description, 2000)), 'C')
    FROM videos v JOIN channels c ON c.id = v.channel_id
    WHERE v.id = vid
$$;
-- +goose StatementEnd

-- +goose StatementBegin
CREATE OR REPLACE FUNCTION video_search_transcript(vid text) RETURNS tsvector LANGUAGE sql STABLE AS $$
    SELECT COALESCE((
        SELECT to_tsvector('english_unaccent', left(string_agg(x.cue->>'t', ' ' ORDER BY x.ord), 300000))
        FROM subtitle_tracks st, jsonb_array_elements(st.cues) WITH ORDINALITY AS x(cue, ord)
        WHERE st.video_id = vid AND st.lang = 'en'), ''::tsvector)
$$;
-- +goose StatementEnd

-- +goose StatementBegin
CREATE OR REPLACE FUNCTION video_search_refresh_meta(vid text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    doc tsvector := video_search_meta(vid);
BEGIN
    IF doc IS NULL THEN
        RETURN; -- no such video
    END IF;
    UPDATE video_search SET meta_doc = doc, updated_at = now() WHERE video_id = vid;
    IF NOT FOUND THEN
        -- A new row gets its transcript too, so every row is complete.
        INSERT INTO video_search (video_id, meta_doc, transcript_doc)
        VALUES (vid, doc, video_search_transcript(vid))
        ON CONFLICT (video_id) DO UPDATE SET meta_doc = EXCLUDED.meta_doc, updated_at = now();
    END IF;
END;
$$;
-- +goose StatementEnd

-- +goose StatementBegin
CREATE OR REPLACE FUNCTION video_search_refresh_transcript(vid text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    UPDATE video_search SET transcript_doc = video_search_transcript(vid), updated_at = now() WHERE video_id = vid;
    IF NOT FOUND THEN
        PERFORM video_search_refresh_meta(vid);
    END IF;
END;
$$;
-- +goose StatementEnd

-- +goose StatementBegin
CREATE OR REPLACE FUNCTION videos_search_trigger() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP = 'INSERT' OR NEW.title IS DISTINCT FROM OLD.title
       OR NEW.description IS DISTINCT FROM OLD.description OR NEW.channel_id IS DISTINCT FROM OLD.channel_id THEN
        PERFORM video_search_refresh_meta(NEW.id);
    END IF;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd

CREATE OR REPLACE TRIGGER videos_search AFTER INSERT OR UPDATE OF title, description, channel_id ON videos
    FOR EACH ROW EXECUTE FUNCTION videos_search_trigger();

-- +goose StatementBegin
CREATE OR REPLACE FUNCTION tracks_search_trigger() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    PERFORM video_search_refresh_transcript(NEW.video_id);
    RETURN NULL;
END;
$$;
-- +goose StatementEnd

CREATE OR REPLACE TRIGGER tracks_search AFTER INSERT OR UPDATE OF cues ON subtitle_tracks
    FOR EACH ROW WHEN (NEW.lang = 'en') EXECUTE FUNCTION tracks_search_trigger();

-- A renamed channel re-indexes its videos (rare: titles change a few times a year).
-- +goose StatementBegin
CREATE OR REPLACE FUNCTION channels_search_trigger() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.title IS DISTINCT FROM OLD.title THEN
        PERFORM video_search_refresh_meta(v.id) FROM videos v WHERE v.channel_id = NEW.id;
    END IF;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd

CREATE OR REPLACE TRIGGER channels_search AFTER UPDATE OF title ON channels
    FOR EACH ROW EXECUTE FUNCTION channels_search_trigger();

-- ---------------------------------------------------------------- maintenance jobs
-- Resumable background jobs (store.RunMaintenance: the hourly db:maintenance task and
-- `stctl maintenance`): a cursor per job, done_at once it has finished.
CREATE TABLE IF NOT EXISTS maintenance_jobs (
    job        text PRIMARY KEY,
    cursor     text NOT NULL DEFAULT '',
    done_at    timestamptz,
    updated_at timestamptz NOT NULL DEFAULT now()
);

-- Videos already in the catalog get their search document from the job, in batches
-- (new and changed videos get it from the triggers above). An empty catalog (a fresh
-- database) has nothing to backfill.
INSERT INTO maintenance_jobs (job, done_at)
SELECT 'video_search_backfill', CASE WHEN EXISTS (SELECT 1 FROM videos) THEN NULL ELSE now() END
ON CONFLICT (job) DO NOTHING;

-- ---------------------------------------------------------------- notifications
-- Per-channel mute: the channel stays followed (feed, inbox) but sends no push.
ALTER TABLE follows ADD COLUMN IF NOT EXISTS muted_at timestamptz;

-- One FCM/APNs registration token per app install. A token belongs to one account at a
-- time: signing in to another account on the same phone moves it.
ALTER TABLE user_devices ADD COLUMN IF NOT EXISTS push_token text, ADD COLUMN IF NOT EXISTS push_token_updated_at timestamptz;

-- Push preferences. Active hours are minutes after local midnight; the device reports
-- its UTC offset (Vietnam, +7, by default). A window with start > end spans midnight.
CREATE TABLE IF NOT EXISTS notification_prefs (
    user_id          uuid PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    enabled          boolean NOT NULL DEFAULT true,
    active_start_min smallint NOT NULL DEFAULT 480 CHECK (active_start_min BETWEEN 0 AND 1439),
    active_end_min   smallint NOT NULL DEFAULT 1320 CHECK (active_end_min BETWEEN 0 AND 1439),
    utc_offset_min   smallint NOT NULL DEFAULT 420 CHECK (utc_offset_min BETWEEN -720 AND 840),
    updated_at       timestamptz NOT NULL DEFAULT now()
);

-- The in-app inbox. Every follower gets a row when a new video is ready; push_state
-- tracks what the delivery job did with it (the inbox shows it either way).
CREATE TABLE IF NOT EXISTS notifications (
    id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id    uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    kind       text NOT NULL CHECK (kind IN ('new_video')),
    channel_id text NOT NULL REFERENCES channels(id),
    video_id   text REFERENCES videos(id) ON DELETE CASCADE,
    created_at timestamptz NOT NULL DEFAULT now(),
    read_at    timestamptz,
    push_state text NOT NULL DEFAULT 'pending' CHECK (push_state IN
               ('pending', 'sent', 'muted', 'off', 'no_device', 'expired')),
    pushed_at  timestamptz,
    UNIQUE (user_id, kind, video_id)
);
CREATE INDEX IF NOT EXISTS notifications_user_idx ON notifications (user_id, id DESC);
CREATE INDEX IF NOT EXISTS notifications_unread_idx ON notifications (user_id) WHERE read_at IS NULL;
CREATE INDEX IF NOT EXISTS notifications_pending_idx ON notifications (user_id, created_at) WHERE push_state = 'pending';
CREATE INDEX IF NOT EXISTS notifications_created_idx ON notifications (created_at);

-- When each user's pending pushes can go out next. The delivery job reads only the rows
-- that are due, so users waiting for their active hours, the next local day (daily cap)
-- or a batching window cost nothing per run. NULL = nothing pending. seq changes every
-- time new notifications arrive, so a delivery run never replaces a newer schedule with
-- one computed from older data.
CREATE TABLE IF NOT EXISTS push_schedule (
    user_id      uuid PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    next_push_at timestamptz,
    seq          bigint NOT NULL DEFAULT 1
);
CREATE INDEX IF NOT EXISTS push_schedule_due_idx ON push_schedule (next_push_at, user_id) WHERE next_push_at IS NOT NULL;

-- Every push sent, for the daily cap (and support questions).
CREATE TABLE IF NOT EXISTS push_sends (
    id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id          uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    sent_at          timestamptz NOT NULL,
    notification_ids bigint[] NOT NULL,
    devices          smallint NOT NULL
);
CREATE INDEX IF NOT EXISTS push_sends_user_idx ON push_sends (user_id, sent_at DESC);

-- New videos whose followers have been given inbox rows (fan-out runs once per video).
CREATE TABLE IF NOT EXISTS video_fanouts (
    video_id   text PRIMARY KEY REFERENCES videos(id) ON DELETE CASCADE,
    recipients integer NOT NULL,
    done_at    timestamptz NOT NULL DEFAULT now()
);

-- New-upload detection for followed channels: YouTube WebSub (PubSubHubbub) push, with
-- RSS polling as the fallback (and as a safety net while a subscription is active).
-- A hub verification is accepted only for a request we sent (websub_requested_at, within
-- an hour) and only once (websub_verified_at).
CREATE TABLE IF NOT EXISTS channel_feeds (
    channel_id          text PRIMARY KEY REFERENCES channels(id) ON DELETE CASCADE,
    websub_state        text NOT NULL DEFAULT 'none' CHECK (websub_state IN
                        ('none', 'requested', 'active', 'denied', 'expired')),
    websub_requested_at timestamptz,
    websub_verified_at  timestamptz,
    websub_lease_until  timestamptz,
    websub_last_push_at timestamptz,
    rss_etag            text NOT NULL DEFAULT '',
    rss_last_modified   text NOT NULL DEFAULT '',
    rss_next_poll_at    timestamptz NOT NULL DEFAULT now(),
    rss_last_polled_at  timestamptz,
    rss_failures        integer NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS channel_feeds_poll_idx ON channel_feeds (rss_next_poll_at);
CREATE INDEX IF NOT EXISTS channel_feeds_lease_idx ON channel_feeds (websub_lease_until);

-- ---------------------------------------------------------------- indexes on live tables
-- A concurrent build that failed (or was cancelled) leaves an INVALID index behind, which
-- IF NOT EXISTS would keep: drop those first so a re-run builds them again.
-- +goose StatementBegin
DO $$
DECLARE
    r record;
BEGIN
    FOR r IN SELECT c.relname FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
             WHERE NOT i.indisvalid AND c.relnamespace = current_schema()::regnamespace
               AND c.relname IN ('channels_search_idx', 'follows_channel_user_idx',
                                 'user_devices_push_token_key', 'videos_ready_popularity_idx',
                                 'videos_metadata_refresh_idx')
    LOOP
        EXECUTE format('DROP INDEX %I', r.relname);
    END LOOP;
END $$;
-- +goose StatementEnd

CREATE INDEX CONCURRENTLY IF NOT EXISTS channels_search_idx ON channels USING gin (search_doc);

-- Fan-out pages through a channel's followers by user_id (FanOutVideo): with only
-- (channel_id) every page re-read the channel's whole follower list. The new index also
-- serves everything the old one did.
CREATE INDEX CONCURRENTLY IF NOT EXISTS follows_channel_user_idx ON follows (channel_id, user_id);
DROP INDEX CONCURRENTLY IF EXISTS follows_channel_idx;

CREATE UNIQUE INDEX CONCURRENTLY IF NOT EXISTS user_devices_push_token_key ON user_devices (push_token) WHERE push_token IS NOT NULL;

-- Search takes subtitle-only matches most popular first (SearchVideos), typeahead too.
CREATE INDEX CONCURRENTLY IF NOT EXISTS videos_ready_popularity_idx ON videos (popularity DESC, id DESC)
    WHERE status = 'ready';

-- Metadata refresh (StaleVideoIDs) takes the oldest refreshed videos first.
CREATE INDEX CONCURRENTLY IF NOT EXISTS videos_metadata_refresh_idx ON videos (metadata_refreshed_at)
    WHERE status NOT IN ('rejected', 'hidden');

-- +goose Down
DROP INDEX CONCURRENTLY IF EXISTS videos_metadata_refresh_idx;
DROP INDEX CONCURRENTLY IF EXISTS videos_ready_popularity_idx;
DROP TABLE IF EXISTS maintenance_jobs, channel_feeds, video_fanouts, push_sends, push_schedule, notifications, notification_prefs;
DROP INDEX CONCURRENTLY IF EXISTS user_devices_push_token_key;
ALTER TABLE user_devices DROP COLUMN IF EXISTS push_token, DROP COLUMN IF EXISTS push_token_updated_at;
CREATE INDEX CONCURRENTLY IF NOT EXISTS follows_channel_idx ON follows (channel_id);
DROP INDEX CONCURRENTLY IF EXISTS follows_channel_user_idx;
ALTER TABLE follows DROP COLUMN IF EXISTS muted_at;
DROP TRIGGER IF EXISTS channels_search ON channels;
DROP TRIGGER IF EXISTS channels_search_doc ON channels;
DROP TRIGGER IF EXISTS tracks_search ON subtitle_tracks;
DROP TRIGGER IF EXISTS videos_search ON videos;
DROP FUNCTION IF EXISTS channels_search_trigger(), tracks_search_trigger(), videos_search_trigger(),
    video_search_refresh_transcript(text), video_search_refresh_meta(text), video_search_transcript(text),
    video_search_meta(text), channels_search_doc_trigger();
DROP TABLE IF EXISTS video_search;
DROP INDEX CONCURRENTLY IF EXISTS channels_search_idx;
ALTER TABLE channels DROP COLUMN IF EXISTS search_doc;
DROP FUNCTION IF EXISTS channel_search_doc(text, text, text);
DROP TEXT SEARCH CONFIGURATION IF EXISTS english_unaccent;
