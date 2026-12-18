-- +goose Up
-- Premium is a time range (6- or 12-month packs, store subscriptions). Wave 3 writes
-- it from verified purchases; wave 2 features read it to lift Free limits.
ALTER TABLE users ADD COLUMN premium_until timestamptz;

-- +goose Down
ALTER TABLE users DROP COLUMN premium_until;
