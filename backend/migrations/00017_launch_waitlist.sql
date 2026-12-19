-- "Notify me at launch" signups from the landing site (web v2, 2026-12-19). One row
-- per address (lowercased); signing up again only refreshes the locale and time.
-- Kept until the launch email has been sent, then deleted with the rest of the list.

-- +goose Up
CREATE TABLE launch_waitlist (
    email      text PRIMARY KEY CHECK (length(email) <= 254),
    locale     text NOT NULL CHECK (locale IN ('en', 'vi')),
    source     text NOT NULL CHECK (source IN ('hero', 'pricing', 'download', 'premium', 'other')),
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);

-- +goose Down
DROP TABLE launch_waitlist;
