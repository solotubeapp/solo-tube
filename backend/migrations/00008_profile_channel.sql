-- Wave 2 (QA #10): Profile and Channel pages.
--
--  * saved_videos: "Save for later" from the video menu, listed on Profile.
--  * watch_days: seconds of video watched per learner-local day, summed over every
--    device (the Profile "Minutes watched" chart). activity_days keeps per-device
--    maxima for the streak, so it cannot hold a cross-device sum.
--  * video_lemmas + lemma_df + channel_vocab: "Words you'll hear often here" on a
--    channel page. Lemma counts are precomputed per video when its English track is
--    stored (trigger); the catalog-wide document frequency is refreshed nightly; a
--    channel's ranked words are cached and recomputed only when the channel gets a
--    new ready video (or the cache is a week old).
--
-- Only new tables, so the migration is quick on a live database. Lemma counts of videos
-- that already exist are filled by a batched, resumable maintenance job
-- (store.BackfillVideoLemmas), not here.

-- +goose Up

CREATE TABLE saved_videos (
    user_id  uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    video_id text NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
    saved_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, video_id)
);
CREATE INDEX saved_videos_recent_idx ON saved_videos (user_id, saved_at DESC, video_id DESC);

CREATE TABLE watch_days (
    user_id   uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    day       date NOT NULL,
    watch_sec real NOT NULL DEFAULT 0 CHECK (watch_sec >= 0),
    PRIMARY KEY (user_id, day)
);

-- Watch history pages by most recent first (watch_progress_recent_idx already covers
-- user_id, updated_at); nothing new is needed there.

-- How often each lemma is spoken in a video's English subtitles. Curly apostrophes are
-- folded; contractions and words under 3 letters are left out; a word maps to its
-- dictionary form through word_forms when the dictionary knows it, otherwise to its
-- lower-case form, or to a capitalised form when it is capitalised every time it occurs
-- (a name: "London"), which the ranking leaves out.
CREATE TABLE video_lemmas (
    video_id text NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
    lemma    text NOT NULL,
    n        integer NOT NULL CHECK (n > 0),
    PRIMARY KEY (video_id, lemma)
);
CREATE INDEX video_lemmas_lemma_idx ON video_lemmas (lemma);

-- +goose StatementBegin
CREATE FUNCTION video_lemmas_refresh(vid text) RETURNS void LANGUAGE sql AS $$
    DELETE FROM video_lemmas WHERE video_id = vid;
    INSERT INTO video_lemmas (video_id, lemma, n)
    SELECT vid, g.lemma, sum(g.n)::int  -- two groups can name one lemma ("march", "marches" -> "March")
    FROM (
        SELECT CASE WHEN bool_or(wf.lemma IS NOT NULL) THEN max(wf.lemma)
                    WHEN bool_and(t.tok ~ '^[A-Z]') THEN initcap(min(t.low))
                    ELSE min(t.low) END AS lemma,
               count(*) AS n
        FROM subtitle_tracks st
        CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(st.cues) = 'array' THEN st.cues ELSE '[]'::jsonb END) AS c(cue)
        CROSS JOIN LATERAL regexp_matches(translate(COALESCE(c.cue->>'t', ''), '’‘', ''''''), '[A-Za-z]+(?:''[A-Za-z]+)*', 'g') AS m(arr)
        CROSS JOIN LATERAL (SELECT m.arr[1] AS tok, lower(m.arr[1]) AS low) t
        LEFT JOIN word_forms wf ON wf.form = t.low
        WHERE st.video_id = vid AND st.lang = 'en'
          AND length(t.low) BETWEEN 3 AND 40 AND strpos(t.low, '''') = 0
        GROUP BY COALESCE(wf.lemma, t.low)
    ) g
    GROUP BY g.lemma;
$$;
-- +goose StatementEnd

-- +goose StatementBegin
CREATE FUNCTION tracks_lemmas_trigger() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    PERFORM video_lemmas_refresh(NEW.video_id);
    RETURN NULL;
END;
$$;
-- +goose StatementEnd

CREATE TRIGGER tracks_lemmas AFTER INSERT OR UPDATE OF cues ON subtitle_tracks
    FOR EACH ROW WHEN (NEW.lang = 'en') EXECUTE FUNCTION tracks_lemmas_trigger();

-- In how many videos each lemma occurs, catalog-wide (store.RefreshLemmaDF, nightly).
CREATE TABLE lemma_df (
    lemma  text PRIMARY KEY,
    videos integer NOT NULL
);

-- A channel's ranked candidate words (store.ChannelVocab). words: [{lemma, score, tier}].
CREATE TABLE channel_vocab (
    channel_id      text PRIMARY KEY REFERENCES channels(id) ON DELETE CASCADE,
    words           jsonb NOT NULL,
    newest_ready_at timestamptz,
    computed_at     timestamptz NOT NULL DEFAULT now()
);

INSERT INTO maintenance_jobs (job) VALUES ('video_lemmas_backfill') ON CONFLICT DO NOTHING;

-- +goose Down
DELETE FROM maintenance_jobs WHERE job = 'video_lemmas_backfill';
DROP TABLE IF EXISTS channel_vocab, lemma_df;
DROP TRIGGER IF EXISTS tracks_lemmas ON subtitle_tracks;
DROP FUNCTION IF EXISTS tracks_lemmas_trigger();
DROP FUNCTION IF EXISTS video_lemmas_refresh(text);
DROP TABLE IF EXISTS video_lemmas, watch_days, saved_videos;
