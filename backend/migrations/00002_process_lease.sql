-- +goose Up
-- A processing run holds a lease instead of relying on the status alone, so a ready
-- video stays visible while it is reprocessed and two workers never run it at once.
ALTER TABLE videos ADD COLUMN process_lease_until timestamptz;

-- +goose Down
ALTER TABLE videos DROP COLUMN process_lease_until;
