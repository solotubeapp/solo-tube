-- +goose Up
-- +goose StatementBegin
CREATE EXTENSION IF NOT EXISTS vector;
CREATE EXTENSION IF NOT EXISTS pg_trgm;

-- ---------------------------------------------------------------- catalog
CREATE TABLE topics (
    id         smallint PRIMARY KEY,
    slug       text NOT NULL UNIQUE,
    name       text NOT NULL,
    sort_order smallint NOT NULL
);

INSERT INTO topics (id, slug, name, sort_order) VALUES
    (1,  'business',  'Business & Startup',   1),
    (2,  'tech',      'Tech & AI',            2),
    (3,  'science',   'Science & Explained',  3),
    (4,  'daily',     'Daily Life & Vlog',    4),
    (5,  'travel',    'Travel',               5),
    (6,  'food',      'Food & Cooking',       6),
    (7,  'tv',        'TV Shows',             7),
    (8,  'movies',    'Movie Reviews',        8),
    (9,  'history',   'History',              9),
    (10, 'fun',       'Entertainment',        10);

CREATE TABLE channels (
    id                    text PRIMARY KEY,               -- YouTube channel id (UC...)
    handle                text,
    title                 text NOT NULL,
    description           text NOT NULL DEFAULT '',
    thumbnail_url         text NOT NULL DEFAULT '',
    uploads_playlist_id   text NOT NULL DEFAULT '',
    subscriber_count      bigint NOT NULL DEFAULT 0,
    video_count           bigint NOT NULL DEFAULT 0,
    default_topic_id      smallint REFERENCES topics(id),
    max_duration_sec      integer NOT NULL DEFAULT 2400,  -- 40 min; admin exception up to 3600
    backfill_limit        integer NOT NULL DEFAULT 20,    -- best N old videos to process
    status                text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'paused', 'removed')),
    last_crawled_at       timestamptz,
    metadata_refreshed_at timestamptz,
    created_at            timestamptz NOT NULL DEFAULT now(),
    updated_at            timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX channels_handle_key ON channels (lower(handle)) WHERE handle IS NOT NULL;

-- Video lifecycle:
--   discovered -> queued_audio (waiting for the home-network edge agent) -> transcribed
--   -> processing -> ready | needs_review | failed ; rejected (shorts/too long/live) ; hidden (admin / gone on YouTube)
CREATE TABLE videos (
    id                    text PRIMARY KEY,               -- YouTube video id
    channel_id            text NOT NULL REFERENCES channels(id),
    title                 text NOT NULL,
    description           text NOT NULL DEFAULT '',
    thumbnail_url         text NOT NULL DEFAULT '',
    published_at          timestamptz NOT NULL,
    duration_sec          integer NOT NULL,
    view_count            bigint NOT NULL DEFAULT 0,
    like_count            bigint NOT NULL DEFAULT 0,
    status                text NOT NULL DEFAULT 'discovered' CHECK (status IN
                          ('discovered', 'queued_audio', 'transcribed', 'processing', 'ready',
                           'needs_review', 'failed', 'rejected', 'hidden')),
    status_reason         text NOT NULL DEFAULT '',
    priority              integer NOT NULL DEFAULT 0,     -- higher = processed first
    attempts              integer NOT NULL DEFAULT 0,
    lease_owner           text,
    lease_expires_at      timestamptz,
    level                 real,                           -- difficulty on the 1..10 scale
    cefr                  text,
    words_per_minute      real,
    features              jsonb NOT NULL DEFAULT '{}'::jsonb,
    embedding             vector(768),
    popularity            real NOT NULL DEFAULT 0,        -- normalised 0..1, recomputed nightly
    ready_at              timestamptz,
    metadata_refreshed_at timestamptz NOT NULL DEFAULT now(),
    created_at            timestamptz NOT NULL DEFAULT now(),
    updated_at            timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX videos_channel_published_idx ON videos (channel_id, published_at DESC);
CREATE INDEX videos_ready_level_idx ON videos (level) WHERE status = 'ready';
CREATE INDEX videos_queue_idx ON videos (priority DESC, published_at DESC) WHERE status = 'queued_audio';
CREATE INDEX videos_ready_at_idx ON videos (ready_at DESC) WHERE status = 'ready';
CREATE INDEX videos_embedding_idx ON videos USING hnsw (embedding vector_cosine_ops);

CREATE TABLE video_topics (
    video_id text NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
    topic_id smallint NOT NULL REFERENCES topics(id),
    weight   real NOT NULL CHECK (weight > 0 AND weight <= 1),
    PRIMARY KEY (video_id, topic_id)
);
CREATE INDEX video_topics_topic_idx ON video_topics (topic_id, weight DESC);

CREATE TABLE tags (
    id   serial PRIMARY KEY,
    slug text NOT NULL UNIQUE,
    name text NOT NULL
);

CREATE TABLE video_tags (
    video_id text NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
    tag_id   integer NOT NULL REFERENCES tags(id),
    weight   real NOT NULL,
    PRIMARY KEY (video_id, tag_id)
);

-- Raw STT output kept for re-segmentation without re-downloading audio.
CREATE TABLE transcripts (
    video_id   text PRIMARY KEY REFERENCES videos(id) ON DELETE CASCADE,
    source     text NOT NULL CHECK (source IN ('stt', 'creator')),
    model      text NOT NULL,
    language   text NOT NULL DEFAULT 'en',
    words      jsonb NOT NULL,    -- [{w,s,e}]
    segments   jsonb NOT NULL,    -- [{text,s,e,avg_logprob,no_speech_prob}]
    created_at timestamptz NOT NULL DEFAULT now()
);

-- One original English track per video + one translation track per native language.
-- Cue ids are shared between the English and translated tracks.
CREATE TABLE subtitle_tracks (
    video_id      text NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
    lang          text NOT NULL,                    -- BCP-47: en, vi, ja ...
    kind          text NOT NULL CHECK (kind IN ('original', 'translation')),
    source        text NOT NULL,                    -- stt | creator | llm
    model_version text NOT NULL DEFAULT '',
    cues          jsonb NOT NULL,                   -- original: [{i,s,e,t}] ; translation: [{i,t}]
    cue_count     integer NOT NULL,
    qa_score      real,
    qa_issues     jsonb NOT NULL DEFAULT '[]'::jsonb,
    status        text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'needs_review', 'published')),
    revision      integer NOT NULL DEFAULT 1,
    created_at    timestamptz NOT NULL DEFAULT now(),
    updated_at    timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (video_id, lang)
);

-- ---------------------------------------------------------------- dictionary
CREATE TABLE word_forms (
    form  text PRIMARY KEY,        -- lower-case surface form ("running")
    lemma text NOT NULL            -- dictionary form ("run")
);

CREATE TABLE dictionary_entries (
    lemma      text NOT NULL,
    lang       text NOT NULL,      -- native language of the meaning
    ipa_us     text NOT NULL DEFAULT '',
    ipa_uk     text NOT NULL DEFAULT '',
    pos        text NOT NULL DEFAULT '',
    meaning    text NOT NULL,      -- short gloss(es) in the native language
    definition text NOT NULL DEFAULT '', -- one-line explanation in the native language
    tip        text NOT NULL DEFAULT '', -- pronunciation tip in the native language
    audio_us   text NOT NULL DEFAULT '',
    audio_uk   text NOT NULL DEFAULT '',
    source     text NOT NULL,      -- curated | llm
    quality    smallint NOT NULL DEFAULT 0, -- curated entries outrank llm ones
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (lemma, lang)
);

-- ---------------------------------------------------------------- users
CREATE TABLE users (
    id             uuid PRIMARY KEY,
    firebase_uid   text NOT NULL UNIQUE,
    email          text,
    display_name   text NOT NULL DEFAULT '',
    photo_url      text NOT NULL DEFAULT '',
    is_anonymous   boolean NOT NULL DEFAULT true,
    auth_providers text[] NOT NULL DEFAULT '{}',
    native_lang    text NOT NULL DEFAULT 'vi',
    level          real NOT NULL DEFAULT 5 CHECK (level >= 1 AND level <= 10),
    interest       vector(768),
    onboarded_at   timestamptz,
    last_seen_at   timestamptz NOT NULL DEFAULT now(),
    created_at     timestamptz NOT NULL DEFAULT now(),
    updated_at     timestamptz NOT NULL DEFAULT now(),
    deleted_at     timestamptz
);
CREATE UNIQUE INDEX users_email_key ON users (lower(email)) WHERE email IS NOT NULL AND deleted_at IS NULL;

CREATE TABLE user_topics (
    user_id  uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    topic_id smallint NOT NULL REFERENCES topics(id),
    weight   real NOT NULL DEFAULT 1,
    PRIMARY KEY (user_id, topic_id)
);

CREATE TABLE user_settings (
    user_id      uuid PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    settings     jsonb NOT NULL DEFAULT '{}'::jsonb,
    updated_at   timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE user_devices (
    user_id       uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    device_id     text NOT NULL,
    platform      text NOT NULL DEFAULT '',
    device_name   text NOT NULL DEFAULT '',
    app_version   text NOT NULL DEFAULT '',
    first_seen_at timestamptz NOT NULL DEFAULT now(),
    last_seen_at  timestamptz NOT NULL DEFAULT now(),
    revoked_at    timestamptz,
    revoke_reason text,
    PRIMARY KEY (user_id, device_id)
);

CREATE TABLE follows (
    user_id    uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    channel_id text NOT NULL REFERENCES channels(id),
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, channel_id)
);
CREATE INDEX follows_channel_idx ON follows (channel_id);

CREATE TABLE watch_progress (
    user_id      uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    video_id     text NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
    position_sec real NOT NULL,
    watched_sec  real NOT NULL DEFAULT 0,
    completed    boolean NOT NULL DEFAULT false,
    updated_at   timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, video_id)
);
CREATE INDEX watch_progress_recent_idx ON watch_progress (user_id, updated_at DESC);

CREATE TABLE video_feedback (
    user_id    uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    video_id   text NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
    type       text NOT NULL CHECK (type IN ('like', 'not_interested', 'block_channel', 'too_hard', 'too_easy')),
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, video_id, type)
);

CREATE TABLE email_otps (
    email       text PRIMARY KEY,
    code_hash   bytea NOT NULL,
    expires_at  timestamptz NOT NULL,
    attempts    smallint NOT NULL DEFAULT 0,
    created_at  timestamptz NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------- behaviour log
-- Append-only. Partitioned by month on server_ts; partitions are created ahead by a scheduled job.
CREATE TABLE events (
    event_id     uuid NOT NULL,
    user_id      uuid,
    anon_id      text,
    session_id   uuid,
    event_type   text NOT NULL,
    video_id     text,
    channel_id   text,
    request_id   uuid,
    rank         integer,
    surface      text,
    position_sec real,
    client_ts    timestamptz,
    server_ts    timestamptz NOT NULL DEFAULT now(),
    platform     text,
    app_version  text,
    props        jsonb NOT NULL DEFAULT '{}'::jsonb,
    PRIMARY KEY (event_id, server_ts)
) PARTITION BY RANGE (server_ts);
CREATE INDEX events_user_ts_idx ON events (user_id, server_ts DESC);
CREATE INDEX events_video_type_ts_idx ON events (video_id, event_type, server_ts DESC);

CREATE TABLE rec_requests (
    request_id    uuid PRIMARY KEY,
    user_id       uuid,
    surface       text NOT NULL,
    model_version text NOT NULL,
    experiment_id text,
    variant       text,
    items         jsonb NOT NULL,
    created_at    timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX rec_requests_user_idx ON rec_requests (user_id, created_at DESC);

CREATE TABLE trending_scores (
    video_id   text PRIMARY KEY REFERENCES videos(id) ON DELETE CASCADE,
    score      real NOT NULL,
    updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX trending_scores_score_idx ON trending_scores (score DESC);

CREATE OR REPLACE FUNCTION ensure_event_partitions(months_ahead integer) RETURNS void AS $$
DECLARE
    m date := date_trunc('month', now())::date;
    i integer;
    name text;
BEGIN
    FOR i IN 0..months_ahead LOOP
        name := 'events_' || to_char(m + (i || ' month')::interval, 'YYYY_MM');
        EXECUTE format(
            'CREATE TABLE IF NOT EXISTS %I PARTITION OF events FOR VALUES FROM (%L) TO (%L)',
            name, m + (i || ' month')::interval, m + ((i + 1) || ' month')::interval);
    END LOOP;
END;
$$ LANGUAGE plpgsql;

SELECT ensure_event_partitions(2);
-- +goose StatementEnd

-- +goose Down
-- +goose StatementBegin
DROP TABLE IF EXISTS trending_scores, rec_requests, events, email_otps, video_feedback, watch_progress,
    follows, user_devices, user_settings, user_topics, users, dictionary_entries, word_forms,
    subtitle_tracks, transcripts, video_tags, tags, video_topics, videos, channels, topics CASCADE;
DROP FUNCTION IF EXISTS ensure_event_partitions(integer);
-- +goose StatementEnd
