package store

import (
	"context"

	"github.com/google/uuid"
)

// UnavailableRecheckAfter keeps reports from rechecking a video YouTube was asked
// about moments ago: a video refreshed within this window is not queued again.
const UnavailableRecheckAfter = "30 minutes"

// ReportVideoUnavailable records that YouTube would not play a video for user and moves
// the video to the front of the metadata refresh (pipeline.RefreshStaleMetadata), which
// hides it when YouTube confirms it is gone, private, not embeddable or blocked in
// Vietnam. One report per learner and video (a new report updates the reason).
// Returns whether the video was queued for a recheck.
func (s *Store) ReportVideoUnavailable(ctx context.Context, user uuid.UUID, videoID, reason string) (bool, error) {
	_, err := s.Pool.Exec(ctx, `
		INSERT INTO video_unavailable_reports (video_id, user_id, reason) VALUES ($1, $2, $3)
		ON CONFLICT (video_id, user_id) DO UPDATE SET reason = EXCLUDED.reason, created_at = now()`, videoID, user, reason)
	if err != nil {
		if IsForeignKeyViolation(err) {
			return false, ErrNotFound
		}
		return false, err
	}
	tag, err := s.Pool.Exec(ctx, `
		UPDATE videos SET metadata_refreshed_at = 'epoch'
		WHERE id = $1 AND status NOT IN ('rejected', 'hidden')
		  AND metadata_refreshed_at < now() - interval '`+UnavailableRecheckAfter+`'
		  AND metadata_refreshed_at > 'epoch'`, videoID)
	if err != nil {
		return false, err
	}
	return tag.RowsAffected() == 1, nil
}

// VideoUnavailableReports counts the learners who reported a video.
func (s *Store) VideoUnavailableReports(ctx context.Context, videoID string) (int, error) {
	var n int
	err := s.Pool.QueryRow(ctx, `SELECT count(*) FROM video_unavailable_reports WHERE video_id = $1`, videoID).Scan(&n)
	return n, err
}
