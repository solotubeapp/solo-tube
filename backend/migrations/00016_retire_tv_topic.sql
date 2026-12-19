-- Retire the "TV Shows" topic (id 7, slug 'tv'): product decision, 9 topics remain.
--
-- The row stays (ids are never reused, and old events / exports may name it) but is
-- marked retired: topics.retired_at. Everything that lists topics or accepts a topic id
-- (GET /v1/topics, the public topic pages and sitemap, PATCH /v1/me, search, the
-- classifier, stctl) offers only topics with retired_at IS NULL.
--
-- Data moved off topic 7, in this order:
--   1. channels.default_topic_id 7      -> 10 (fun, Entertainment): the closest topic left.
--   2. channel_suggestions.topic_id 7   -> 10, for the same reason (the board shows it).
--   3. videos whose only topic was 7    -> their channel's default topic (after step 1,
--      never 7), or 10 when the channel has none; weight 1.
--   4. videos with 7 and other topics   -> 7 is dropped and the remaining weights are
--      renormalised to sum to 1 (the classifier writes weights that sum to 1 and the
--      feed's topic score relies on it).
--   5. user_topics rows for 7           -> deleted. A learner left with fewer than 3
--      topics keeps the rest; the app asks for 3 again only when they edit topics.
--
-- A trigger then keeps retired topics out of video_topics, user_topics,
-- channels.default_topic_id and channel_suggestions.topic_id, so no code path (or a
-- stale client, or a hand-written query) can attach new rows to a retired topic.
-- Rows that already point at a retired topic are left alone when other columns change.
--
-- Down un-retires the topic and drops the guard; the moved rows are not moved back
-- (which videos were "tv" is not kept: re-run the classifier if it is ever needed).

-- +goose Up
-- +goose StatementBegin
ALTER TABLE topics ADD COLUMN IF NOT EXISTS retired_at timestamptz;

UPDATE topics SET retired_at = now() WHERE id = 7 AND retired_at IS NULL;

UPDATE channels SET default_topic_id = 10, updated_at = now() WHERE default_topic_id = 7;

UPDATE channel_suggestions SET topic_id = 10 WHERE topic_id = 7;

-- 3. Only topic was tv: move the row to the channel's topic (or fun).
UPDATE video_topics vt
SET topic_id = COALESCE(c.default_topic_id, 10), weight = 1
FROM videos v
JOIN channels c ON c.id = v.channel_id
WHERE vt.video_id = v.id AND vt.topic_id = 7
  AND NOT EXISTS (SELECT 1 FROM video_topics o WHERE o.video_id = vt.video_id AND o.topic_id <> 7);

-- 4. tv among others: renormalise the others, then drop tv.
UPDATE video_topics vt
SET weight = LEAST(1, vt.weight / s.total)
FROM (
    SELECT video_id, sum(weight) AS total
    FROM video_topics
    WHERE topic_id <> 7 AND video_id IN (SELECT video_id FROM video_topics WHERE topic_id = 7)
    GROUP BY video_id
) s
WHERE vt.video_id = s.video_id AND vt.topic_id <> 7;

DELETE FROM video_topics WHERE topic_id = 7;

DELETE FROM user_topics WHERE topic_id = 7;

-- Guard: TG_ARGV[0] names the topic column of the table the trigger is on.
CREATE OR REPLACE FUNCTION topic_not_retired() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    tid smallint := (to_jsonb(NEW) ->> TG_ARGV[0])::smallint;
BEGIN
    IF tid IS NULL THEN
        RETURN NEW;
    END IF;
    IF TG_OP = 'UPDATE' AND tid IS NOT DISTINCT FROM (to_jsonb(OLD) ->> TG_ARGV[0])::smallint THEN
        RETURN NEW;
    END IF;
    IF EXISTS (SELECT 1 FROM topics WHERE id = tid AND retired_at IS NOT NULL) THEN
        RAISE EXCEPTION 'topic % is retired', tid USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
END
$$;

DROP TRIGGER IF EXISTS video_topics_topic_active ON video_topics;
CREATE TRIGGER video_topics_topic_active BEFORE INSERT OR UPDATE OF topic_id ON video_topics
    FOR EACH ROW EXECUTE FUNCTION topic_not_retired('topic_id');
DROP TRIGGER IF EXISTS user_topics_topic_active ON user_topics;
CREATE TRIGGER user_topics_topic_active BEFORE INSERT OR UPDATE OF topic_id ON user_topics
    FOR EACH ROW EXECUTE FUNCTION topic_not_retired('topic_id');
DROP TRIGGER IF EXISTS channels_topic_active ON channels;
CREATE TRIGGER channels_topic_active BEFORE INSERT OR UPDATE OF default_topic_id ON channels
    FOR EACH ROW EXECUTE FUNCTION topic_not_retired('default_topic_id');
DROP TRIGGER IF EXISTS channel_suggestions_topic_active ON channel_suggestions;
CREATE TRIGGER channel_suggestions_topic_active BEFORE INSERT OR UPDATE OF topic_id ON channel_suggestions
    FOR EACH ROW EXECUTE FUNCTION topic_not_retired('topic_id');
-- +goose StatementEnd

-- +goose Down
-- +goose StatementBegin
DROP TRIGGER IF EXISTS channel_suggestions_topic_active ON channel_suggestions;
DROP TRIGGER IF EXISTS channels_topic_active ON channels;
DROP TRIGGER IF EXISTS user_topics_topic_active ON user_topics;
DROP TRIGGER IF EXISTS video_topics_topic_active ON video_topics;
DROP FUNCTION IF EXISTS topic_not_retired();
ALTER TABLE topics DROP COLUMN IF EXISTS retired_at;
-- +goose StatementEnd
