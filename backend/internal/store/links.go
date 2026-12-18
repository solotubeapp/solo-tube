package store

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"math/big"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

// ShortLinkIDLen is the length of a /s/<id> link id: 62^8 ≈ 2·10^14 ids, so ids
// cannot be enumerated and a random collision needs ~10^7 links per retry.
const ShortLinkIDLen = 8

const base62 = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"

// NewShortLinkID returns a random base62 id.
func NewShortLinkID() (string, error) {
	b := make([]byte, ShortLinkIDLen)
	max := big.NewInt(int64(len(base62)))
	for i := range b {
		n, err := rand.Int(rand.Reader, max)
		if err != nil {
			return "", err
		}
		b[i] = base62[n.Int64()]
	}
	return string(b), nil
}

// LinkPreview is the text of a link's landing page and its link preview (Open
// Graph). The server writes it from its own data when the link is made.
type LinkPreview struct {
	Title       string `json:"title"`
	Description string `json:"description"`
	Image       string `json:"image,omitempty"`
	// Quote and Native are a shared sentence and its translation (landing page body).
	Quote  string `json:"quote,omitempty"`
	Native string `json:"native,omitempty"`
	// Source names the video a sentence or word card comes from.
	Source string `json:"source,omitempty"`
}

// ShortLink is a /s/<id> share link.
type ShortLink struct {
	ID        string          `json:"id"`
	Kind      string          `json:"kind"`
	Target    json.RawMessage `json:"target"`
	Preview   LinkPreview     `json:"preview"`
	CreatedAt time.Time       `json:"created_at"`
}

// CreateShortLink stores a link, or returns the creator's existing link for the same
// target (key). A nil creator always makes a new link.
func (s *Store) CreateShortLink(ctx context.Context, creator uuid.UUID, kind string, target json.RawMessage, key string, p LinkPreview) (ShortLink, error) {
	var by *uuid.UUID
	if creator != uuid.Nil {
		by = &creator
	}
	prev, err := json.Marshal(p)
	if err != nil {
		return ShortLink{}, err
	}
	for range 5 {
		id, err := NewShortLinkID()
		if err != nil {
			return ShortLink{}, err
		}
		var l ShortLink
		var raw []byte
		err = s.Pool.QueryRow(ctx, `
			INSERT INTO short_links (id, kind, target, preview, target_key, created_by)
			VALUES ($1, $2, $3, $4, $5, $6)
			ON CONFLICT (created_by, target_key) WHERE created_by IS NOT NULL DO UPDATE SET created_by = EXCLUDED.created_by
			RETURNING id, kind, target, preview, created_at`, id, kind, target, prev, key, by).
			Scan(&l.ID, &l.Kind, &l.Target, &raw, &l.CreatedAt)
		if err == nil {
			if err := json.Unmarshal(raw, &l.Preview); err != nil {
				return ShortLink{}, err
			}
			return l, nil
		}
		if !IsUniqueViolation(err) { // a unique violation here is an id collision: retry
			return ShortLink{}, err
		}
	}
	return ShortLink{}, fmt.Errorf("could not allocate a short link id")
}

// GetShortLink loads a link by id.
func (s *Store) GetShortLink(ctx context.Context, id string) (ShortLink, error) {
	var l ShortLink
	var raw []byte
	err := s.Pool.QueryRow(ctx, `SELECT id, kind, target, preview, created_at FROM short_links WHERE id = $1`, id).
		Scan(&l.ID, &l.Kind, &l.Target, &raw, &l.CreatedAt)
	if err != nil {
		return l, notFound(err)
	}
	return l, json.Unmarshal(raw, &l.Preview)
}

// AddLinkClicks adds batched click counts to short links (ids[i] gets n[i]).
func (s *Store) AddLinkClicks(ctx context.Context, ids []string, n []int64) error {
	if len(ids) == 0 {
		return nil
	}
	_, err := s.Pool.Exec(ctx, `
		UPDATE short_links l SET clicks = l.clicks + c.n, last_click_at = now()
		FROM unnest($1::text[], $2::bigint[]) AS c(id, n) WHERE l.id = c.id`, ids, n)
	return err
}

// AddInviteClicks adds batched click counts to invite codes (codes[i] gets n[i]).
func (s *Store) AddInviteClicks(ctx context.Context, codes []string, n []int64) error {
	if len(codes) == 0 {
		return nil
	}
	_, err := s.Pool.Exec(ctx, `
		UPDATE referral_codes r SET clicks = r.clicks + c.n
		FROM unnest($1::text[], $2::bigint[]) AS c(code, n) WHERE r.code = c.code`, codes, n)
	return err
}

// ShareCue is one published subtitle line with its translation.
type ShareCue struct {
	Index  int
	Start  float64
	EN     string
	Native string // "" when the language has no published track
}

// CueForShare loads line cue (its "i") of a ready video's published English track and
// its translation in lang.
func (s *Store) CueForShare(ctx context.Context, videoID string, cue int, lang string) (ShareCue, error) {
	c := ShareCue{Index: cue}
	err := s.Pool.QueryRow(ctx, `
		SELECT (e.c->>'s')::float8, e.c->>'t',
		       COALESCE((SELECT x->>'t' FROM subtitle_tracks tr, jsonb_array_elements(tr.cues) x
		                 WHERE tr.video_id = $1 AND tr.lang = $3 AND tr.status = 'published' AND (x->>'i')::int = $2 LIMIT 1), '')
		FROM subtitle_tracks st
		JOIN videos v ON v.id = st.video_id AND v.status = 'ready'
		CROSS JOIN LATERAL (SELECT y AS c FROM jsonb_array_elements(st.cues) y WHERE (y->>'i')::int = $2 LIMIT 1) e
		WHERE st.video_id = $1 AND st.lang = 'en' AND st.status = 'published'`, videoID, cue, lang).Scan(&c.Start, &c.EN, &c.Native)
	if errors.Is(err, pgx.ErrNoRows) {
		return c, ErrNotFound
	}
	return c, err
}
