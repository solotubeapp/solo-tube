package store

import (
	"context"
	"errors"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

// SeasonalConfig holds the admin switches of the seasonal themes (one row).
type SeasonalConfig struct {
	Enabled        bool       // false = kill switch: no pack is served
	EffectsEnabled bool       // false = packs show without animations
	ForcePack      *string    // a pack shown regardless of the date
	ForceUntil     *time.Time // end of the override (nil = until cleared)
	UpdatedAt      time.Time
}

// GetSeasonalConfig reads the switches. A missing row reads as the defaults.
func (s *Store) GetSeasonalConfig(ctx context.Context) (SeasonalConfig, error) {
	c := SeasonalConfig{Enabled: true, EffectsEnabled: true}
	err := s.Pool.QueryRow(ctx, `
		SELECT enabled, effects_enabled, force_pack, force_until, updated_at FROM seasonal_config WHERE id`).
		Scan(&c.Enabled, &c.EffectsEnabled, &c.ForcePack, &c.ForceUntil, &c.UpdatedAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return c, nil
	}
	return c, err
}

// SetSeasonalEnabled flips the kill switch.
func (s *Store) SetSeasonalEnabled(ctx context.Context, on bool) error {
	return s.updateSeasonal(ctx, `enabled = $1`, on)
}

// SetSeasonalEffects turns the animations of every pack on or off.
func (s *Store) SetSeasonalEffects(ctx context.Context, on bool) error {
	return s.updateSeasonal(ctx, `effects_enabled = $1`, on)
}

// ForceSeasonalPack shows pack regardless of the date until until (nil = until cleared);
// an empty pack returns to the date windows.
func (s *Store) ForceSeasonalPack(ctx context.Context, pack string, until *time.Time) error {
	var p *string
	if pack != "" {
		p = &pack
	} else {
		until = nil
	}
	return s.updateSeasonal(ctx, `force_pack = $1, force_until = $2`, p, until)
}

func (s *Store) updateSeasonal(ctx context.Context, set string, args ...any) error {
	_, err := s.Pool.Exec(ctx, `
		INSERT INTO seasonal_config (id) VALUES (true) ON CONFLICT DO NOTHING;`)
	if err != nil {
		return err
	}
	_, err = s.Pool.Exec(ctx, `UPDATE seasonal_config SET `+set+`, updated_at = now() WHERE id`, args...)
	return err
}

// SeasonalPlaylistIDs returns a pack's curated video ids, in order.
func (s *Store) SeasonalPlaylistIDs(ctx context.Context, pack string) ([]string, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT video_id FROM seasonal_playlist_items WHERE pack_id = $1 ORDER BY position, added_at, video_id`, pack)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowTo[string])
}

// AddSeasonalPlaylistVideos appends videos to a pack's playlist (already listed ones
// keep their place). Unknown video ids fail with a foreign-key error.
func (s *Store) AddSeasonalPlaylistVideos(ctx context.Context, pack string, ids []string) error {
	_, err := s.Pool.Exec(ctx, `
		INSERT INTO seasonal_playlist_items (pack_id, video_id, position)
		SELECT $1, x.id, COALESCE((SELECT max(position) FROM seasonal_playlist_items WHERE pack_id = $1), 0) + x.ord::int
		FROM unnest($2::text[]) WITH ORDINALITY AS x(id, ord)
		ON CONFLICT (pack_id, video_id) DO NOTHING`, pack, ids)
	return err
}

// RemoveSeasonalPlaylistVideos removes videos from a pack's playlist (all when ids is empty).
func (s *Store) RemoveSeasonalPlaylistVideos(ctx context.Context, pack string, ids []string) error {
	if len(ids) == 0 {
		_, err := s.Pool.Exec(ctx, `DELETE FROM seasonal_playlist_items WHERE pack_id = $1`, pack)
		return err
	}
	_, err := s.Pool.Exec(ctx, `DELETE FROM seasonal_playlist_items WHERE pack_id = $1 AND video_id = ANY($2)`, pack, ids)
	return err
}

// TaggedReadyVideoIDs returns ready videos carrying any of the tag slugs, strongest tag
// weight first, then most popular. Index-backed (tags.slug, video_tags_tag_idx).
func (s *Store) TaggedReadyVideoIDs(ctx context.Context, slugs []string, exclude []string, limit int) ([]string, error) {
	if len(slugs) == 0 || limit <= 0 {
		return []string{}, nil
	}
	rows, err := s.Pool.Query(ctx, `
		SELECT v.id FROM (
			SELECT vt.video_id, max(vt.weight) AS w
			FROM tags t JOIN video_tags vt ON vt.tag_id = t.id
			WHERE t.slug = ANY($1)
			GROUP BY vt.video_id
		) x
		JOIN videos v ON v.id = x.video_id AND v.status = 'ready'
		WHERE v.id <> ALL($2)
		ORDER BY x.w DESC, v.popularity DESC, v.id
		LIMIT $3`, slugs, exclude, limit)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowTo[string])
}

// PublicCards returns ready videos as cards without anyone's progress (cacheable).
func (s *Store) PublicCards(ctx context.Context, ids []string) ([]VideoCard, error) {
	return s.CardsByIDs(ctx, uuid.Nil, ids)
}
