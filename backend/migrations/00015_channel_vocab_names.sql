-- Channel words: brands and names that share a spelling with a common word
-- (QA round 4 #7: "Apple" on a tech channel was taught as "quả táo", the fruit).
--
-- video_lemmas_refresh now also counts a word as a name (a capitalised lemma, which
-- the ranking leaves out) when it is capitalised inside sentences more often than it
-- is written in lower case, even when the dictionary knows the common word. Sentence
-- starts (a cue's first word, a word after . ! ?) and words in capitals ("BUDGET")
-- say nothing either way. Same rules as app/lib/data/channel_vocab.dart lemmaCounts.
--
-- Every video is counted again by the video_lemmas_backfill job (it counts videos
-- that have no counts); the channels' cached words are dropped so they are ranked
-- again from the new counts as the job goes. Pre-launch, so the short gap is fine.

-- +goose Up
-- +goose StatementBegin
CREATE OR REPLACE FUNCTION video_lemmas_refresh(vid text) RETURNS void LANGUAGE sql AS $$
    DELETE FROM video_lemmas WHERE video_id = vid;
    INSERT INTO video_lemmas (video_id, lemma, n)
    SELECT vid, g.lemma, sum(g.n)::int  -- two groups can name one lemma ("march", "marches" -> "March")
    FROM (
        SELECT CASE WHEN count(*) FILTER (WHERE t.mid_caps) > count(*) FILTER (WHERE t.tok ~ '^[a-z]') THEN initcap(min(t.low))
                    WHEN bool_or(wf.lemma IS NOT NULL) THEN max(wf.lemma)
                    WHEN bool_and(t.tok ~ '^[A-Z]') THEN initcap(min(t.low))
                    ELSE min(t.low) END AS lemma,
               count(*) AS n
        FROM subtitle_tracks st
        CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(st.cues) = 'array' THEN st.cues ELSE '[]'::jsonb END) AS c(cue)
        -- arr[1]: what comes before the word (spaces, punctuation), arr[2]: the word.
        CROSS JOIN LATERAL regexp_matches(translate(COALESCE(c.cue->>'t', ''), '’‘', ''''''), '([^A-Za-z]*)([A-Za-z]+(?:''[A-Za-z]+)*)', 'g')
            WITH ORDINALITY AS m(arr, pos)
        CROSS JOIN LATERAL (
            SELECT m.arr[2] AS tok, lower(m.arr[2]) AS low,
                   (m.arr[2] ~ '^[A-Z][a-z]' AND m.pos > 1 AND m.arr[1] !~ '[.!?\n]') AS mid_caps
        ) t
        LEFT JOIN word_forms wf ON wf.form = t.low
        WHERE st.video_id = vid AND st.lang = 'en'
          AND length(t.low) BETWEEN 3 AND 40 AND strpos(t.low, '''') = 0
        GROUP BY COALESCE(wf.lemma, t.low)
    ) g
    GROUP BY g.lemma;
$$;
-- +goose StatementEnd

DELETE FROM video_lemmas;
DELETE FROM channel_vocab;
INSERT INTO maintenance_jobs (job) VALUES ('video_lemmas_backfill')
ON CONFLICT (job) DO UPDATE SET cursor = '', done_at = NULL, updated_at = now();

-- +goose Down
-- +goose StatementBegin
CREATE OR REPLACE FUNCTION video_lemmas_refresh(vid text) RETURNS void LANGUAGE sql AS $$
    DELETE FROM video_lemmas WHERE video_id = vid;
    INSERT INTO video_lemmas (video_id, lemma, n)
    SELECT vid, g.lemma, sum(g.n)::int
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
