package store

import (
	"context"
	"encoding/json"

	"github.com/jackc/pgx/v5"
)

// VideoStatus returns a video's pipeline status.
func (s *Store) VideoStatus(ctx context.Context, id string) (string, error) {
	var st string
	err := s.Pool.QueryRow(ctx, `SELECT status FROM videos WHERE id = $1`, id).Scan(&st)
	return st, notFound(err)
}

// ImportProcessed stores a video processed elsewhere (the home batch pipeline) in one
// transaction: transcript, tracks, analysis and status, so a failure leaves nothing
// half-written for the worker to pick up.
func (s *Store) ImportProcessed(ctx context.Context, videoID, sttModel string, words, segments any,
	tracks []Track, a VideoAnalysis, status, reason string) error {
	w, err := json.Marshal(words)
	if err != nil {
		return err
	}
	sg, err := json.Marshal(segments)
	if err != nil {
		return err
	}
	return s.Tx(ctx, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, `
			INSERT INTO transcripts (video_id, source, model, language, words, segments) VALUES ($1, 'stt', $2, 'en', $3, $4)
			ON CONFLICT (video_id) DO UPDATE SET source = EXCLUDED.source, model = EXCLUDED.model,
				language = EXCLUDED.language, words = EXCLUDED.words, segments = EXCLUDED.segments, created_at = now()`,
			videoID, sttModel, w, sg); err != nil {
			return err
		}
		for _, t := range tracks {
			if err := saveTrack(ctx, tx, t); err != nil {
				return err
			}
		}
		if err := saveAnalysis(ctx, tx, videoID, a); err != nil {
			return err
		}
		_, err := tx.Exec(ctx, `
			UPDATE videos SET status = $2, status_reason = $3, lease_owner = NULL, lease_expires_at = NULL,
			       process_lease_until = NULL,
			       ready_at = CASE WHEN $2 = 'ready' THEN COALESCE(ready_at, now()) ELSE ready_at END,
			       updated_at = now()
			WHERE id = $1`, videoID, status, reason)
		return err
	})
}
