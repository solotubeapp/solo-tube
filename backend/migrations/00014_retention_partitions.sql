-- Retention for the two append-only logs (final review #10, #33).
--
--  * ensure_monthly_partitions(parent, months_ahead): the monthly partition maker of
--    events (00001), for any table partitioned by month. A month already covered by
--    another partition (rec_requests_legacy below) is skipped instead of failing.
--  * rec_requests becomes partitioned by month on created_at, like events, so the
--    maintenance job can drop whole months past REC_REQUESTS_RETENTION_DAYS (and events
--    past EVENTS_RETENTION_DAYS) instead of deleting rows. The rows logged so far stay,
--    as one partition (rec_requests_legacy) that ends with the current month; it is
--    dropped like any other once that month is past the retention.
--
-- The primary key of a partitioned table must contain the partition key, so it is now
-- (request_id, created_at); request ids are random UUIDs, so this changes nothing.
-- Attaching the old table scans it once (to check its rows end before the bound) while
-- rec_requests is locked; feed logging ignores errors, so a slow attach never fails a
-- request, and lock_timeout keeps the rename from queueing behind a long query.

-- +goose Up
-- +goose StatementBegin
SET LOCAL lock_timeout = '10s';

CREATE OR REPLACE FUNCTION ensure_monthly_partitions(parent text, months_ahead integer) RETURNS void AS $$
DECLARE
    m date := date_trunc('month', now())::date;
    i integer;
    name text;
BEGIN
    FOR i IN 0..months_ahead LOOP
        name := parent || '_' || to_char(m + (i || ' month')::interval, 'YYYY_MM');
        BEGIN
            EXECUTE format(
                'CREATE TABLE IF NOT EXISTS %I PARTITION OF %I FOR VALUES FROM (%L) TO (%L)',
                name, parent, m + (i || ' month')::interval, m + ((i + 1) || ' month')::interval);
        EXCEPTION WHEN invalid_object_definition THEN
            NULL; -- the month overlaps an existing partition: it is covered already
        END;
    END LOOP;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION ensure_event_partitions(months_ahead integer) RETURNS void AS $$
BEGIN
    PERFORM ensure_monthly_partitions('events', months_ahead);
END;
$$ LANGUAGE plpgsql;

ALTER TABLE rec_requests RENAME TO rec_requests_legacy;
-- A partition takes its primary key from the parent: (request_id, created_at) replaces
-- the old one on request_id when the table is attached below.
ALTER TABLE rec_requests_legacy DROP CONSTRAINT rec_requests_pkey;
ALTER INDEX rec_requests_user_idx RENAME TO rec_requests_legacy_user_idx;

CREATE TABLE rec_requests (
    request_id    uuid NOT NULL,
    user_id       uuid,
    surface       text NOT NULL,
    model_version text NOT NULL,
    experiment_id text,
    variant       text,
    items         jsonb NOT NULL,
    created_at    timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (request_id, created_at)
) PARTITION BY RANGE (created_at);
CREATE INDEX rec_requests_user_idx ON rec_requests (user_id, created_at DESC);

DO $$
BEGIN
    EXECUTE format('ALTER TABLE rec_requests ATTACH PARTITION rec_requests_legacy FOR VALUES FROM (MINVALUE) TO (%L)',
        date_trunc('month', now()) + interval '1 month');
END
$$;

SELECT ensure_monthly_partitions('rec_requests', 2);
-- +goose StatementEnd

-- +goose Down
-- +goose StatementBegin
CREATE TABLE rec_requests_plain (
    request_id    uuid PRIMARY KEY,
    user_id       uuid,
    surface       text NOT NULL,
    model_version text NOT NULL,
    experiment_id text,
    variant       text,
    items         jsonb NOT NULL,
    created_at    timestamptz NOT NULL DEFAULT now()
);
INSERT INTO rec_requests_plain SELECT request_id, user_id, surface, model_version, experiment_id, variant, items, created_at
    FROM rec_requests ON CONFLICT (request_id) DO NOTHING;
DROP TABLE rec_requests;
ALTER TABLE rec_requests_plain RENAME TO rec_requests;
ALTER TABLE rec_requests RENAME CONSTRAINT rec_requests_plain_pkey TO rec_requests_pkey;
CREATE INDEX rec_requests_user_idx ON rec_requests (user_id, created_at DESC);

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
DROP FUNCTION IF EXISTS ensure_monthly_partitions(text, integer);
-- +goose StatementEnd
