-- +goose Up
-- +goose StatementBegin
-- Clips: 20-60 s self-contained moments cut from long videos (16:9, played through the
-- embedded YouTube player with start/end; never Shorts). Picked by an LLM after
-- translation, validated in code (cue-aligned, no overlap, duration bounds).
-- A re-run hides clips it no longer picks instead of deleting them, so saved clips
-- (and the flashcards built on them) keep working.
CREATE TABLE clips (
    id            uuid PRIMARY KEY,
    video_id      text NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
    start_sec     real NOT NULL CHECK (start_sec >= 0),
    end_sec       real NOT NULL,
    first_cue     integer NOT NULL,                 -- cue ids (subtitle_tracks cues "i"), inclusive
    last_cue      integer NOT NULL,
    title         text NOT NULL,                    -- short hook shown on the clip
    level         real,                             -- inherited from the video (1..10)
    quality       real NOT NULL DEFAULT 0.5 CHECK (quality >= 0 AND quality <= 1), -- picker's confidence
    popularity    real NOT NULL DEFAULT 0,          -- in-app engagement 0..1, recomputed with trending
    status        text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'hidden')),
    model_version text NOT NULL DEFAULT '',
    created_at    timestamptz NOT NULL DEFAULT now(),
    updated_at    timestamptz NOT NULL DEFAULT now(),
    CHECK (end_sec > start_sec),
    CHECK (last_cue >= first_cue),
    UNIQUE (video_id, start_sec, end_sec)
);
CREATE INDEX clips_video_idx ON clips (video_id, start_sec) WHERE status = 'active';
CREATE INDEX clips_level_idx ON clips (level) WHERE status = 'active';
CREATE INDEX clips_created_idx ON clips (created_at DESC) WHERE status = 'active';
CREATE INDEX clips_popularity_idx ON clips (popularity DESC) WHERE status = 'active';

-- Saved clips (wave 3 builds clip flashcards on this list).
CREATE TABLE saved_clips (
    user_id    uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    clip_id    uuid NOT NULL REFERENCES clips(id) ON DELETE CASCADE,
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, clip_id)
);
CREATE INDEX saved_clips_user_idx ON saved_clips (user_id, created_at DESC, clip_id DESC);
CREATE INDEX saved_clips_clip_idx ON saved_clips (clip_id);

-- "Not recently seen" for the clip feed reads the learner's clip_view events by user and time.
-- events is partitioned and large, and a partitioned table cannot be indexed CONCURRENTLY:
-- only the parent index is created here (ON ONLY: instant, no partition is scanned or
-- locked). Partitions created from now on get their copy automatically; the existing ones
-- are indexed CONCURRENTLY and attached by the maintenance job (store.BuildPartitionIndexes,
-- `stctl maintenance`), after which the parent index becomes valid.
CREATE INDEX events_user_clip_view_idx ON ONLY events (user_id, server_ts DESC) WHERE event_type = 'clip_view';
-- +goose StatementEnd

-- +goose Down
-- +goose StatementBegin
DROP INDEX IF EXISTS events_user_clip_view_idx;
DROP TABLE IF EXISTS saved_clips, clips;
-- +goose StatementEnd
