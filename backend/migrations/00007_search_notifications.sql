-- +goose Up
-- +goose StatementBegin

-- ---------------------------------------------------------------- search
-- English stemming with accents folded ("café" finds "cafe", "Hà Nội" finds "ha noi").
CREATE EXTENSION IF NOT EXISTS unaccent;
CREATE TEXT SEARCH CONFIGURATION english_unaccent (COPY = english);
ALTER TEXT SEARCH CONFIGURATION english_unaccent
    ALTER MAPPING FOR hword, hword_part, word WITH unaccent, english_stem;

-- Channels: title and handle rank first, the "about" text last.
ALTER TABLE channels ADD COLUMN search_doc tsvector GENERATED ALWAYS AS (
    setweight(to_tsvector('english_unaccent', title), 'A') ||
    setweight(to_tsvector('english_unaccent', coalesce(handle, '')), 'A') ||
    setweight(to_tsvector('english_unaccent', left(description, 1000)), 'C')) STORED;
CREATE INDEX channels_search_idx ON channels USING gin (search_doc);

-- One search document per video. It spans three tables (video, channel, English
-- subtitles), so it is kept up to date by triggers instead of a generated column.
-- Metadata and transcript are separate vectors: metadata decides most of the rank and
-- stays small, while the transcript only widens recall.
CREATE TABLE video_search (
    video_id       text PRIMARY KEY REFERENCES videos(id) ON DELETE CASCADE,
    meta_doc       tsvector NOT NULL,                       -- title (A), channel (B), description (C)
    transcript_doc tsvector NOT NULL DEFAULT ''::tsvector,  -- English subtitles (D)
    updated_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX video_search_meta_idx ON video_search USING gin (meta_doc);
CREATE INDEX video_search_transcript_idx ON video_search USING gin (transcript_doc);

CREATE FUNCTION video_search_refresh_meta(vid text) RETURNS void LANGUAGE sql AS $$
    INSERT INTO video_search (video_id, meta_doc)
    SELECT v.id,
           setweight(to_tsvector('english_unaccent', v.title), 'A') ||
           setweight(to_tsvector('english_unaccent', c.title), 'B') ||
           setweight(to_tsvector('english_unaccent', left(v.description, 2000)), 'C')
    FROM videos v JOIN channels c ON c.id = v.channel_id
    WHERE v.id = vid
    ON CONFLICT (video_id) DO UPDATE SET meta_doc = EXCLUDED.meta_doc, updated_at = now();
$$;

CREATE FUNCTION video_search_refresh_transcript(vid text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM video_search WHERE video_id = vid) THEN
        PERFORM video_search_refresh_meta(vid);
    END IF;
    UPDATE video_search SET
        transcript_doc = COALESCE((
            SELECT to_tsvector('english_unaccent', left(string_agg(x.cue->>'t', ' ' ORDER BY x.ord), 300000))
            FROM subtitle_tracks st, jsonb_array_elements(st.cues) WITH ORDINALITY AS x(cue, ord)
            WHERE st.video_id = vid AND st.lang = 'en'), ''::tsvector),
        updated_at = now()
    WHERE video_id = vid;
END;
$$;

CREATE FUNCTION videos_search_trigger() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP = 'INSERT' OR NEW.title IS DISTINCT FROM OLD.title
       OR NEW.description IS DISTINCT FROM OLD.description OR NEW.channel_id IS DISTINCT FROM OLD.channel_id THEN
        PERFORM video_search_refresh_meta(NEW.id);
    END IF;
    RETURN NULL;
END;
$$;
CREATE TRIGGER videos_search AFTER INSERT OR UPDATE OF title, description, channel_id ON videos
    FOR EACH ROW EXECUTE FUNCTION videos_search_trigger();

CREATE FUNCTION tracks_search_trigger() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    PERFORM video_search_refresh_transcript(NEW.video_id);
    RETURN NULL;
END;
$$;
CREATE TRIGGER tracks_search AFTER INSERT OR UPDATE OF cues ON subtitle_tracks
    FOR EACH ROW WHEN (NEW.lang = 'en') EXECUTE FUNCTION tracks_search_trigger();

-- A renamed channel re-indexes its videos (rare: titles change a few times a year).
CREATE FUNCTION channels_search_trigger() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.title IS DISTINCT FROM OLD.title THEN
        PERFORM video_search_refresh_meta(v.id) FROM videos v WHERE v.channel_id = NEW.id;
    END IF;
    RETURN NULL;
END;
$$;
CREATE TRIGGER channels_search AFTER UPDATE OF title ON channels
    FOR EACH ROW EXECUTE FUNCTION channels_search_trigger();

SELECT video_search_refresh_meta(id) FROM videos;
SELECT video_search_refresh_transcript(video_id) FROM subtitle_tracks WHERE lang = 'en';

-- ---------------------------------------------------------------- notifications
-- Per-channel mute: the channel stays followed (feed, inbox) but sends no push.
ALTER TABLE follows ADD COLUMN muted_at timestamptz;

-- One FCM/APNs registration token per app install. A token belongs to one account at a
-- time: signing in to another account on the same phone moves it.
ALTER TABLE user_devices ADD COLUMN push_token text, ADD COLUMN push_token_updated_at timestamptz;
CREATE UNIQUE INDEX user_devices_push_token_key ON user_devices (push_token) WHERE push_token IS NOT NULL;

-- Push preferences. Active hours are minutes after local midnight; the device reports
-- its UTC offset (Vietnam, +7, by default). A window with start > end spans midnight.
CREATE TABLE notification_prefs (
    user_id          uuid PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    enabled          boolean NOT NULL DEFAULT true,
    active_start_min smallint NOT NULL DEFAULT 480 CHECK (active_start_min BETWEEN 0 AND 1439),
    active_end_min   smallint NOT NULL DEFAULT 1320 CHECK (active_end_min BETWEEN 0 AND 1439),
    utc_offset_min   smallint NOT NULL DEFAULT 420 CHECK (utc_offset_min BETWEEN -720 AND 840),
    updated_at       timestamptz NOT NULL DEFAULT now()
);

-- The in-app inbox. Every follower gets a row when a new video is ready; push_state
-- tracks what the delivery job did with it (the inbox shows it either way).
CREATE TABLE notifications (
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
CREATE INDEX notifications_user_idx ON notifications (user_id, id DESC);
CREATE INDEX notifications_unread_idx ON notifications (user_id) WHERE read_at IS NULL;
CREATE INDEX notifications_pending_idx ON notifications (user_id, created_at) WHERE push_state = 'pending';
CREATE INDEX notifications_created_idx ON notifications (created_at);

-- Every push sent, for the daily cap (and support questions).
CREATE TABLE push_sends (
    id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id          uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    sent_at          timestamptz NOT NULL,
    notification_ids bigint[] NOT NULL,
    devices          smallint NOT NULL
);
CREATE INDEX push_sends_user_idx ON push_sends (user_id, sent_at DESC);

-- New videos whose followers have been given inbox rows (fan-out runs once per video).
CREATE TABLE video_fanouts (
    video_id   text PRIMARY KEY REFERENCES videos(id) ON DELETE CASCADE,
    recipients integer NOT NULL,
    done_at    timestamptz NOT NULL DEFAULT now()
);

-- New-upload detection for followed channels: YouTube WebSub (PubSubHubbub) push, with
-- RSS polling as the fallback (and as a safety net while a subscription is active).
CREATE TABLE channel_feeds (
    channel_id          text PRIMARY KEY REFERENCES channels(id) ON DELETE CASCADE,
    websub_state        text NOT NULL DEFAULT 'none' CHECK (websub_state IN
                        ('none', 'requested', 'active', 'denied', 'expired')),
    websub_requested_at timestamptz,
    websub_lease_until  timestamptz,
    websub_last_push_at timestamptz,
    rss_etag            text NOT NULL DEFAULT '',
    rss_last_modified   text NOT NULL DEFAULT '',
    rss_next_poll_at    timestamptz NOT NULL DEFAULT now(),
    rss_last_polled_at  timestamptz,
    rss_failures        integer NOT NULL DEFAULT 0
);
CREATE INDEX channel_feeds_poll_idx ON channel_feeds (rss_next_poll_at);
CREATE INDEX channel_feeds_lease_idx ON channel_feeds (websub_lease_until);
-- +goose StatementEnd

-- +goose Down
-- +goose StatementBegin
DROP TABLE IF EXISTS channel_feeds, video_fanouts, push_sends, notifications, notification_prefs;
DROP INDEX IF EXISTS user_devices_push_token_key;
ALTER TABLE user_devices DROP COLUMN IF EXISTS push_token, DROP COLUMN IF EXISTS push_token_updated_at;
ALTER TABLE follows DROP COLUMN IF EXISTS muted_at;
DROP TRIGGER IF EXISTS channels_search ON channels;
DROP TRIGGER IF EXISTS tracks_search ON subtitle_tracks;
DROP TRIGGER IF EXISTS videos_search ON videos;
DROP FUNCTION IF EXISTS channels_search_trigger(), tracks_search_trigger(), videos_search_trigger(),
    video_search_refresh_transcript(text), video_search_refresh_meta(text);
DROP TABLE IF EXISTS video_search;
DROP INDEX IF EXISTS channels_search_idx;
ALTER TABLE channels DROP COLUMN IF EXISTS search_doc;
DROP TEXT SEARCH CONFIGURATION IF EXISTS english_unaccent;
-- +goose StatementEnd
