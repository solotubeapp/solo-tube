-- Wave 3 review: store-state ordering of subscriptions.
--
--  * subscriptions.state_signed_at: when the store signed the state stored here (Apple
--    signedDate of the transaction, renewal info or notification). state_at (the
--    purchase date) alone ties for every event about the same transaction (refund,
--    renewal-preference change), so a replayed older payload could overwrite a newer
--    one. SaveSubscription applies a state only when (state_at, state_signed_at) is not
--    older than the stored pair.
--
-- A constant default makes ADD COLUMN a catalog-only change (no table rewrite); the
-- short lock_timeout keeps it from queueing behind a long query on a busy table.

-- +goose Up
SET LOCAL lock_timeout = '5s';
ALTER TABLE subscriptions ADD COLUMN IF NOT EXISTS state_signed_at timestamptz NOT NULL DEFAULT 'epoch';

-- +goose Down
ALTER TABLE subscriptions DROP COLUMN IF EXISTS state_signed_at;
