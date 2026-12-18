package store

import (
	"context"
	"fmt"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

// ---------------------------------------------------------------- channels (page, following)

// ChannelPage loads one active channel for the caller.
func (s *Store) ChannelPage(ctx context.Context, user uuid.UUID, id string) (ChannelSummary, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT `+channelSummarySQL+`
		FROM channels c `+channelSummaryJoins+`
		WHERE c.id = $2 AND c.status = 'active'`, user, id)
	if err != nil {
		return ChannelSummary{}, err
	}
	c, err := pgx.CollectExactlyOneRow(rows, scanChannelSummary)
	return c, notFound(err)
}

// ChannelVideoSort orders a channel's videos.
type ChannelVideoSort string

// Channel video orders.
const (
	SortLatest  ChannelVideoSort = "latest"
	SortEasiest ChannelVideoSort = "easiest"
)

// ChannelVideos pages through a channel's ready videos, newest or easiest first.
// The cursor is the last item's sort key: published_at (latest) or level (easiest), plus id.
func (s *Store) ChannelVideos(ctx context.Context, user uuid.UUID, channelID string, sort ChannelVideoSort,
	afterTS time.Time, afterLevel float32, afterID string, limit int) ([]VideoCard, error) {
	var where, order string
	args := []any{user, channelID, limit}
	switch sort {
	case SortEasiest:
		where, order = `(COALESCE(v.level, 5), v.id) > ($4::real, $5::text)`, `COALESCE(v.level, 5), v.id`
		if afterID == "" {
			afterLevel = -1
		}
		args = append(args, afterLevel, afterID)
	default:
		where, order = `(v.published_at, v.id) < ($4, $5::text)`, `v.published_at DESC, v.id DESC`
		if afterTS.IsZero() {
			afterTS = time.Now().Add(100 * 365 * 24 * time.Hour)
		}
		args = append(args, afterTS, afterID)
	}
	rows, err := s.Pool.Query(ctx, `
		SELECT `+cardColumns+`
		FROM videos v JOIN channels c ON c.id = v.channel_id
		LEFT JOIN watch_progress wp ON wp.user_id = $1 AND wp.video_id = v.id
		WHERE v.channel_id = $2 AND v.status = 'ready' AND v.duration_sec > 60 AND `+where+`
		ORDER BY `+order+` LIMIT $3`, args...)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, scanCard)
}

// FollowedChannels lists the channels a user follows, most recently active first.
func (s *Store) FollowedChannels(ctx context.Context, user uuid.UUID) ([]ChannelSummary, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT `+channelSummarySQL+`
		FROM follows f0 JOIN channels c ON c.id = f0.channel_id `+channelSummaryJoins+`
		WHERE f0.user_id = $1
		ORDER BY st.latest DESC NULLS LAST, c.title
		LIMIT 1000`, user)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, scanChannelSummary)
}

// SetChannelMuted mutes or unmutes push alerts for a followed channel. ErrNotFound when
// the user does not follow it.
func (s *Store) SetChannelMuted(ctx context.Context, user uuid.UUID, channelID string, muted bool) error {
	tag, err := s.Pool.Exec(ctx, `
		UPDATE follows SET muted_at = CASE WHEN $3 THEN COALESCE(muted_at, now()) END
		WHERE user_id = $1 AND channel_id = $2`, user, channelID, muted)
	if err == nil && tag.RowsAffected() == 0 {
		return ErrNotFound
	}
	return err
}

// ---------------------------------------------------------------- push tokens & prefs

// SetPushToken stores the push token of one app install. A token that was registered by
// another account (same phone, other sign-in) moves to this one.
func (s *Store) SetPushToken(ctx context.Context, user uuid.UUID, deviceID, platform, token string) error {
	return s.Tx(ctx, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, `
			UPDATE user_devices SET push_token = NULL, push_token_updated_at = now()
			WHERE push_token = $3 AND NOT (user_id = $1 AND device_id = $2)`, user, deviceID, token); err != nil {
			return err
		}
		_, err := tx.Exec(ctx, `
			INSERT INTO user_devices (user_id, device_id, platform, push_token, push_token_updated_at)
			VALUES ($1, $2, $3, $4, now())
			ON CONFLICT (user_id, device_id) DO UPDATE SET push_token = EXCLUDED.push_token,
				platform = CASE WHEN EXCLUDED.platform <> '' THEN EXCLUDED.platform ELSE user_devices.platform END,
				push_token_updated_at = now(), last_seen_at = now(), revoked_at = NULL, revoke_reason = NULL`,
			user, deviceID, platform, token)
		return err
	})
}

// DeletePushToken forgets the push token of one app install (sign-out, push turned off).
func (s *Store) DeletePushToken(ctx context.Context, user uuid.UUID, deviceID string) error {
	_, err := s.Pool.Exec(ctx, `
		UPDATE user_devices SET push_token = NULL, push_token_updated_at = now()
		WHERE user_id = $1 AND device_id = $2 AND push_token IS NOT NULL`, user, deviceID)
	return err
}

// ClearPushTokens drops tokens FCM reported as no longer registered.
func (s *Store) ClearPushTokens(ctx context.Context, tokens []string) (int64, error) {
	if len(tokens) == 0 {
		return 0, nil
	}
	tag, err := s.Pool.Exec(ctx, `
		UPDATE user_devices SET push_token = NULL, push_token_updated_at = now()
		WHERE push_token = ANY($1::text[])`, tokens)
	return tag.RowsAffected(), err
}

// NotificationPrefs are a user's push settings.
type NotificationPrefs struct {
	Enabled        bool  `json:"enabled"`
	ActiveStartMin int16 `json:"active_start_min"`
	ActiveEndMin   int16 `json:"active_end_min"`
	UTCOffsetMin   int16 `json:"utc_offset_min"`
}

// DefaultNotificationPrefs: on, 8:00-22:00 Vietnam time.
var DefaultNotificationPrefs = NotificationPrefs{Enabled: true, ActiveStartMin: 8 * 60, ActiveEndMin: 22 * 60, UTCOffsetMin: 7 * 60}

// GetNotificationPrefs returns the stored prefs or the defaults.
func (s *Store) GetNotificationPrefs(ctx context.Context, user uuid.UUID) (NotificationPrefs, error) {
	p := DefaultNotificationPrefs
	err := s.Pool.QueryRow(ctx, `
		SELECT enabled, active_start_min, active_end_min, utc_offset_min FROM notification_prefs WHERE user_id = $1`, user).
		Scan(&p.Enabled, &p.ActiveStartMin, &p.ActiveEndMin, &p.UTCOffsetMin)
	if err != nil && notFound(err) == ErrNotFound {
		return DefaultNotificationPrefs, nil
	}
	return p, err
}

// NotificationPrefsPatch holds optional changes.
type NotificationPrefsPatch struct {
	Enabled        *bool
	ActiveStartMin *int16
	ActiveEndMin   *int16
	UTCOffsetMin   *int16
}

// UpdateNotificationPrefs applies a partial update and returns the result.
func (s *Store) UpdateNotificationPrefs(ctx context.Context, user uuid.UUID, p NotificationPrefsPatch) (NotificationPrefs, error) {
	d := DefaultNotificationPrefs
	var out NotificationPrefs
	err := s.Pool.QueryRow(ctx, `
		INSERT INTO notification_prefs (user_id, enabled, active_start_min, active_end_min, utc_offset_min)
		VALUES ($1, COALESCE($2::boolean, $6::boolean), COALESCE($3::smallint, $7::smallint),
		        COALESCE($4::smallint, $8::smallint), COALESCE($5::smallint, $9::smallint))
		ON CONFLICT (user_id) DO UPDATE SET
			enabled = COALESCE($2::boolean, notification_prefs.enabled),
			active_start_min = COALESCE($3::smallint, notification_prefs.active_start_min),
			active_end_min = COALESCE($4::smallint, notification_prefs.active_end_min),
			utc_offset_min = COALESCE($5::smallint, notification_prefs.utc_offset_min),
			updated_at = now()
		RETURNING enabled, active_start_min, active_end_min, utc_offset_min`,
		user, p.Enabled, p.ActiveStartMin, p.ActiveEndMin, p.UTCOffsetMin,
		d.Enabled, d.ActiveStartMin, d.ActiveEndMin, d.UTCOffsetMin).
		Scan(&out.Enabled, &out.ActiveStartMin, &out.ActiveEndMin, &out.UTCOffsetMin)
	if err != nil {
		return out, err
	}
	// New active hours or time zone: pending pushes may go out sooner than scheduled.
	_, err = s.Pool.Exec(ctx, `
		UPDATE push_schedule SET next_push_at = LEAST(next_push_at, now()), seq = seq + 1
		WHERE user_id = $1 AND next_push_at IS NOT NULL`, user)
	return out, err
}

// ---------------------------------------------------------------- inbox

// InboxItem is one notification as the app shows it.
type InboxItem struct {
	ID        int64      `json:"id"`
	Kind      string     `json:"kind"`
	CreatedAt time.Time  `json:"created_at"`
	Read      bool       `json:"read"`
	Channel   ChannelRef `json:"channel"`
	Video     *VideoCard `json:"video"`
}

// Inbox pages through a user's notifications, newest first. beforeID 0 = first page.
// Notifications whose video is no longer available are left out.
func (s *Store) Inbox(ctx context.Context, user uuid.UUID, beforeID int64, limit int) ([]InboxItem, error) {
	if beforeID <= 0 {
		beforeID = 1<<63 - 1
	}
	rows, err := s.Pool.Query(ctx, `
		SELECT n.id, n.kind, n.created_at, n.read_at IS NOT NULL, `+cardColumns+`
		FROM notifications n
		JOIN videos v ON v.id = n.video_id AND v.status = 'ready'
		JOIN channels c ON c.id = n.channel_id
		LEFT JOIN watch_progress wp ON wp.user_id = $1 AND wp.video_id = v.id
		WHERE n.user_id = $1 AND n.id < $2
		ORDER BY n.id DESC LIMIT $3`, user, beforeID, limit)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (InboxItem, error) {
		var it InboxItem
		var c VideoCard
		err := r.Scan(&it.ID, &it.Kind, &it.CreatedAt, &it.Read, &c.ID, &c.Title, &c.ThumbnailURL, &c.DurationSec,
			&c.PublishedAt, &c.Level, &c.CEFR, &c.TopicIDs, &c.Channel.ID, &c.Channel.Title, &c.Channel.ThumbnailURL,
			&c.PositionSec, &c.Completed)
		it.Channel, it.Video = c.Channel, &c
		return it, err
	})
}

// UnreadCount counts unread notifications whose video is available.
func (s *Store) UnreadCount(ctx context.Context, user uuid.UUID) (int, error) {
	var n int
	err := s.Pool.QueryRow(ctx, `
		SELECT count(*) FROM notifications n JOIN videos v ON v.id = n.video_id AND v.status = 'ready'
		WHERE n.user_id = $1 AND n.read_at IS NULL`, user).Scan(&n)
	return n, err
}

// MarkRead marks the given notifications (or all when ids is nil) as read.
func (s *Store) MarkRead(ctx context.Context, user uuid.UUID, ids []int64, all bool) (int64, error) {
	if !all && len(ids) == 0 {
		return 0, nil
	}
	tag, err := s.Pool.Exec(ctx, `
		UPDATE notifications SET read_at = now()
		WHERE user_id = $1 AND read_at IS NULL AND ($3 OR id = ANY($2::bigint[]))`, user, ids, all)
	return tag.RowsAffected(), err
}

// ---------------------------------------------------------------- fan-out

// FreshReadyWithoutFanout lists videos that became ready recently, are new uploads
// (published at most maxAge before they were ready, so backfilled old videos never
// notify) and have not been fanned out yet.
func (s *Store) FreshReadyWithoutFanout(ctx context.Context, now time.Time, readyWithin, maxAge time.Duration, limit int) ([]string, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT v.id FROM videos v
		WHERE v.status = 'ready' AND v.ready_at > $1::timestamptz - $2::interval
		  AND v.published_at > v.ready_at - $3::interval AND v.duration_sec > 60
		  AND NOT EXISTS (SELECT 1 FROM video_fanouts f WHERE f.video_id = v.id)
		ORDER BY v.ready_at LIMIT $4`, now, interval(readyWithin), interval(maxAge), limit)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowTo[string])
}

// FanOutVideo gives every follower of the video's channel an inbox row, in batches of
// batch followers so no single transaction grows with the channel's audience, and
// schedules their push for pushAt at the latest (see DuePushUsers). It is idempotent:
// re-running it (crash, retry) adds nothing twice. Only a fresh, ready, long-form upload
// fans out (see FreshReadyWithoutFanout); returns the recipients.
func (s *Store) FanOutVideo(ctx context.Context, videoID string, now, pushAt time.Time, maxAge time.Duration, batch int) (int, error) {
	var channelID string
	err := s.Pool.QueryRow(ctx, `
		SELECT channel_id FROM videos
		WHERE id = $1 AND status = 'ready' AND duration_sec > 60 AND published_at > COALESCE(ready_at, $2) - $3::interval`,
		videoID, now, interval(maxAge)).Scan(&channelID)
	if err != nil {
		return 0, notFound(err)
	}
	total := 0
	after := uuid.Nil
	for {
		var last uuid.UUID
		var n int
		// follows_channel_user_idx makes every page an index range scan.
		err := s.Pool.QueryRow(ctx, `
			WITH page AS (
				SELECT user_id FROM follows WHERE channel_id = $1 AND user_id > $2 ORDER BY user_id LIMIT $3),
			ins AS (
				INSERT INTO notifications (user_id, kind, channel_id, video_id, created_at)
				SELECT user_id, 'new_video', $1, $4, $5 FROM page
				ON CONFLICT (user_id, kind, video_id) DO NOTHING
				RETURNING user_id),
			due AS (
				INSERT INTO push_schedule AS ps (user_id, next_push_at)
				SELECT user_id, $6 FROM ins
				ON CONFLICT (user_id) DO UPDATE SET
					next_push_at = LEAST(ps.next_push_at, EXCLUDED.next_push_at), seq = ps.seq + 1)
			SELECT COALESCE(max(user_id::text), '00000000-0000-0000-0000-000000000000')::uuid, count(*)::int FROM page`,
			channelID, after, batch, videoID, now, pushAt).Scan(&last, &n)
		if err != nil {
			return total, err
		}
		total += n
		if n < batch {
			break
		}
		after = last
	}
	_, err = s.Pool.Exec(ctx, `
		INSERT INTO video_fanouts (video_id, recipients, done_at) VALUES ($1, $2, $3)
		ON CONFLICT (video_id) DO NOTHING`, videoID, total, now)
	return total, err
}

// ---------------------------------------------------------------- push delivery

// DueUser is a user whose pending pushes are due (push_schedule).
type DueUser struct {
	ID    uuid.UUID
	DueAt time.Time
	Seq   int64 // pass to SchedulePush: a newer fan-out wins over this run's schedule
}

// DuePushUsers pages through users whose next push is due at now, in due order. The
// keyset (afterDue, afterID) is the last row of the previous page (zero values: from
// the start). Users waiting for their active hours, the next local day or a batching
// window are not read at all.
func (s *Store) DuePushUsers(ctx context.Context, now, afterDue time.Time, afterID uuid.UUID, limit int) ([]DueUser, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT user_id, next_push_at, seq FROM push_schedule
		WHERE next_push_at <= $1 AND (next_push_at, user_id) > ($2, $3)
		ORDER BY next_push_at, user_id LIMIT $4`, now, afterDue, afterID, limit)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowToStructByPos[DueUser])
}

// PushScheduleSeq returns the user's schedule version (0 when there is none).
func (s *Store) PushScheduleSeq(ctx context.Context, user uuid.UUID) (int64, error) {
	var seq int64
	err := s.Pool.QueryRow(ctx, `SELECT seq FROM push_schedule WHERE user_id = $1`, user).Scan(&seq)
	if notFound(err) == ErrNotFound {
		return 0, nil
	}
	return seq, err
}

// SchedulePush stores when the user's pending pushes can go out next (nil: nothing is
// pending). It only applies if nothing new arrived since the caller read seq; otherwise
// the newer schedule (which is already due) stays and the next run plans again.
func (s *Store) SchedulePush(ctx context.Context, user uuid.UUID, seq int64, next *time.Time) error {
	_, err := s.Pool.Exec(ctx, `
		INSERT INTO push_schedule AS ps (user_id, next_push_at, seq) VALUES ($1, $3, $2)
		ON CONFLICT (user_id) DO UPDATE SET next_push_at = EXCLUDED.next_push_at
		WHERE ps.seq = $2`, user, seq, next)
	return err
}

// PendingPush is a notification waiting for push, with what the message needs.
type PendingPush struct {
	ID           int64
	ChannelID    string
	ChannelTitle string
	VideoID      string
	VideoTitle   string
	CreatedAt    time.Time
	Muted        bool // the channel is muted or no longer followed
}

// MaxPendingPushLoad bounds the pending notifications one delivery pass loads per user.
const MaxPendingPushLoad = 500

// PushContext is everything the delivery job needs to decide about one user.
type PushContext struct {
	Prefs      NotificationPrefs
	NativeLang string
	Tokens     []string
	Pending    []PendingPush
}

// LoadPushContext loads prefs, push tokens and pending notifications of a user.
func (s *Store) LoadPushContext(ctx context.Context, user uuid.UUID) (PushContext, error) {
	pc := PushContext{Prefs: DefaultNotificationPrefs}
	err := s.Pool.QueryRow(ctx, `
		SELECT u.native_lang, COALESCE(p.enabled, $2::boolean), COALESCE(p.active_start_min, $3::smallint),
		       COALESCE(p.active_end_min, $4::smallint), COALESCE(p.utc_offset_min, $5::smallint),
		       COALESCE((SELECT array_agg(d.push_token ORDER BY d.push_token_updated_at DESC) FROM user_devices d
		                 WHERE d.user_id = u.id AND d.push_token IS NOT NULL AND d.revoked_at IS NULL), '{}')
		FROM users u LEFT JOIN notification_prefs p ON p.user_id = u.id
		WHERE u.id = $1 AND u.deleted_at IS NULL`, user,
		DefaultNotificationPrefs.Enabled, DefaultNotificationPrefs.ActiveStartMin, DefaultNotificationPrefs.ActiveEndMin,
		DefaultNotificationPrefs.UTCOffsetMin).
		Scan(&pc.NativeLang, &pc.Prefs.Enabled, &pc.Prefs.ActiveStartMin, &pc.Prefs.ActiveEndMin, &pc.Prefs.UTCOffsetMin, &pc.Tokens)
	if err != nil {
		return pc, notFound(err)
	}
	rows, err := s.Pool.Query(ctx, `
		SELECT n.id, n.channel_id, c.title, COALESCE(n.video_id, ''), COALESCE(v.title, ''), n.created_at,
		       f.user_id IS NULL OR f.muted_at IS NOT NULL OR COALESCE(v.status, '') <> 'ready'
		FROM notifications n
		JOIN channels c ON c.id = n.channel_id
		LEFT JOIN videos v ON v.id = n.video_id
		LEFT JOIN follows f ON f.user_id = n.user_id AND f.channel_id = n.channel_id
		WHERE n.user_id = $1 AND n.push_state = 'pending'
		ORDER BY n.created_at, n.id LIMIT $2`, user, MaxPendingPushLoad)
	if err != nil {
		return pc, err
	}
	pc.Pending, err = pgx.CollectRows(rows, pgx.RowToStructByPos[PendingPush])
	return pc, err
}

// PushesSince counts pushes sent to a user since t (the daily cap).
func (s *Store) PushesSince(ctx context.Context, user uuid.UUID, t time.Time) (int, error) {
	var n int
	err := s.Pool.QueryRow(ctx, `SELECT count(*) FROM push_sends WHERE user_id = $1 AND sent_at >= $2`, user, t).Scan(&n)
	return n, err
}

// SetPushState moves pending notifications to a final push state.
func (s *Store) SetPushState(ctx context.Context, ids []int64, state string, at time.Time) error {
	if len(ids) == 0 {
		return nil
	}
	_, err := s.Pool.Exec(ctx, `
		UPDATE notifications SET push_state = $2, pushed_at = CASE WHEN $2 = 'sent' THEN $3::timestamptz END
		WHERE id = ANY($1::bigint[]) AND push_state = 'pending'`, ids, state, at)
	return err
}

// RecordPush logs a sent push and marks its notifications sent, atomically.
func (s *Store) RecordPush(ctx context.Context, user uuid.UUID, ids []int64, devices int, at time.Time) error {
	return s.Tx(ctx, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, `INSERT INTO push_sends (user_id, sent_at, notification_ids, devices) VALUES ($1, $2, $3, $4)`,
			user, at, ids, devices); err != nil {
			return err
		}
		_, err := tx.Exec(ctx, `
			UPDATE notifications SET push_state = 'sent', pushed_at = $2
			WHERE id = ANY($1::bigint[]) AND push_state = 'pending'`, ids, at)
		return err
	})
}

// PruneNotifications deletes inbox rows and push logs older than keep, in bounded batches.
func (s *Store) PruneNotifications(ctx context.Context, now time.Time, keep time.Duration) (int64, error) {
	tag, err := s.Pool.Exec(ctx, `
		DELETE FROM notifications WHERE id IN (
			SELECT id FROM notifications WHERE created_at < $1::timestamptz - $2::interval LIMIT 50000)`, now, interval(keep))
	if err != nil {
		return 0, err
	}
	if _, err := s.Pool.Exec(ctx, `
		DELETE FROM push_sends WHERE id IN (
			SELECT id FROM push_sends WHERE sent_at < $1::timestamptz - $2::interval LIMIT 50000)`, now, interval(keep)); err != nil {
		return 0, err
	}
	return tag.RowsAffected(), nil
}

// ---------------------------------------------------------------- new-upload detection

// ChannelFeed is the detection state of one followed channel.
type ChannelFeed struct {
	ChannelID       string
	WebSubState     string
	WebSubLeaseTill *time.Time
	RSSETag         string
	RSSLastModified string
	RSSFailures     int
}

// SyncChannelFeeds makes sure every active channel with followers has a feed row.
func (s *Store) SyncChannelFeeds(ctx context.Context) error {
	_, err := s.Pool.Exec(ctx, `
		INSERT INTO channel_feeds (channel_id)
		SELECT c.id FROM channels c
		WHERE c.status = 'active' AND EXISTS (SELECT 1 FROM follows f WHERE f.channel_id = c.id)
		ON CONFLICT (channel_id) DO NOTHING`)
	return err
}

// ChannelsToSubscribe lists followed channels whose WebSub subscription is missing,
// expired or expires before renewBefore, and that were not asked for in the last retryAfter.
func (s *Store) ChannelsToSubscribe(ctx context.Context, now time.Time, renewBefore, retryAfter time.Duration, limit int) ([]string, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT cf.channel_id FROM channel_feeds cf JOIN channels c ON c.id = cf.channel_id AND c.status = 'active'
		WHERE EXISTS (SELECT 1 FROM follows f WHERE f.channel_id = cf.channel_id)
		  AND (cf.websub_lease_until IS NULL OR cf.websub_lease_until < $1::timestamptz + $2::interval)
		  AND (cf.websub_requested_at IS NULL OR cf.websub_requested_at < $1::timestamptz - $3::interval)
		ORDER BY cf.websub_lease_until NULLS FIRST LIMIT $4`, now, interval(renewBefore), interval(retryAfter), limit)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowTo[string])
}

// MarkWebSubRequested records a subscription request about to be sent to the hub. at
// identifies the request: the hub's verification must come back within the verify
// window and is accepted once (ConfirmWebSubRequest).
func (s *Store) MarkWebSubRequested(ctx context.Context, channelID string, at time.Time) error {
	_, err := s.Pool.Exec(ctx, `
		UPDATE channel_feeds SET websub_requested_at = $2,
		       websub_state = CASE WHEN websub_state = 'active' THEN 'active' ELSE 'requested' END
		WHERE channel_id = $1`, channelID, at)
	return err
}

// PendingWebSubRequest returns when the subscription request awaiting the hub's
// verification was sent: one sent after now-window and not verified yet. ok is false
// when there is none (the verification is not for a request of ours).
func (s *Store) PendingWebSubRequest(ctx context.Context, channelID string, now time.Time, window time.Duration) (time.Time, bool, error) {
	var at time.Time
	err := s.Pool.QueryRow(ctx, `
		SELECT websub_requested_at FROM channel_feeds
		WHERE channel_id = $1 AND websub_requested_at > $2::timestamptz - $3::interval
		  AND websub_requested_at <= $2::timestamptz
		  AND (websub_verified_at IS NULL OR websub_verified_at < websub_requested_at)`,
		channelID, now, interval(window)).Scan(&at)
	if notFound(err) == ErrNotFound {
		return time.Time{}, false, nil
	}
	return at, err == nil, err
}

// ConfirmWebSubRequest applies the hub's answer to the pending request sent at
// requestedAt (active with a lease, or denied) and uses the request up, so the same
// verification cannot be replayed. Returns false when that request is no longer pending.
func (s *Store) ConfirmWebSubRequest(ctx context.Context, channelID string, requestedAt, now time.Time, state string, leaseUntil *time.Time) (bool, error) {
	tag, err := s.Pool.Exec(ctx, `
		UPDATE channel_feeds SET websub_state = $3, websub_lease_until = $4, websub_verified_at = $5
		WHERE channel_id = $1 AND websub_requested_at = $2
		  AND (websub_verified_at IS NULL OR websub_verified_at < websub_requested_at)`,
		channelID, requestedAt, state, leaseUntil, now)
	return err == nil && tag.RowsAffected() == 1, err
}

// WantsWebSub reports whether a subscription to this channel is wanted (it has followers
// and a feed row). Hub verification requests for anything else are refused.
func (s *Store) WantsWebSub(ctx context.Context, channelID string) (bool, error) {
	var ok bool
	err := s.Pool.QueryRow(ctx, `
		SELECT EXISTS (SELECT 1 FROM channel_feeds cf WHERE cf.channel_id = $1)
		   AND EXISTS (SELECT 1 FROM follows f WHERE f.channel_id = $1)`, channelID).Scan(&ok)
	return ok, err
}

// MarkWebSubPush records that the hub delivered a notification for the channel.
func (s *Store) MarkWebSubPush(ctx context.Context, channelID string, at time.Time) error {
	_, err := s.Pool.Exec(ctx, `UPDATE channel_feeds SET websub_last_push_at = $2 WHERE channel_id = $1`, channelID, at)
	return err
}

// DueRSSPolls returns followed channels whose RSS poll is due.
func (s *Store) DueRSSPolls(ctx context.Context, now time.Time, limit int) ([]ChannelFeed, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT cf.channel_id, cf.websub_state, cf.websub_lease_until, cf.rss_etag, cf.rss_last_modified, cf.rss_failures
		FROM channel_feeds cf JOIN channels c ON c.id = cf.channel_id AND c.status = 'active'
		WHERE cf.rss_next_poll_at <= $1 AND EXISTS (SELECT 1 FROM follows f WHERE f.channel_id = cf.channel_id)
		ORDER BY cf.rss_next_poll_at LIMIT $2`, now, limit)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowToStructByPos[ChannelFeed])
}

// SaveRSSPoll stores the result of one RSS poll and when to poll next.
func (s *Store) SaveRSSPoll(ctx context.Context, channelID, etag, lastModified string, failures int, polledAt, next time.Time) error {
	_, err := s.Pool.Exec(ctx, `
		UPDATE channel_feeds SET rss_etag = $2, rss_last_modified = $3, rss_failures = $4,
		       rss_last_polled_at = $5, rss_next_poll_at = $6
		WHERE channel_id = $1`, channelID, etag, lastModified, failures, polledAt, next)
	return err
}

// KnownVideoIDs returns which of ids are already in the catalog.
func (s *Store) KnownVideoIDs(ctx context.Context, ids []string) (map[string]bool, error) {
	rows, err := s.Pool.Query(ctx, `SELECT id FROM videos WHERE id = ANY($1::text[])`, ids)
	if err != nil {
		return nil, err
	}
	known, err := pgx.CollectRows(rows, pgx.RowTo[string])
	out := make(map[string]bool, len(known))
	for _, id := range known {
		out[id] = true
	}
	return out, err
}

// StaleVideoIDs lists catalog videos whose YouTube metadata is older than age (YouTube
// API terms: refresh stored data at least every 30 days), oldest first. Served by
// videos_metadata_refresh_idx (same predicate).
func (s *Store) StaleVideoIDs(ctx context.Context, now time.Time, age time.Duration, limit int) ([]string, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT id FROM videos
		WHERE status NOT IN ('rejected', 'hidden') AND metadata_refreshed_at < $1::timestamptz - $2::interval
		ORDER BY metadata_refreshed_at LIMIT $3`, now, interval(age), limit)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowTo[string])
}

// EstimateVideoCount is the planner's estimate of the catalog size (no table scan; 0
// before the first ANALYZE). Good enough to size batch jobs.
func (s *Store) EstimateVideoCount(ctx context.Context) (int64, error) {
	var n int64
	err := s.Pool.QueryRow(ctx, `SELECT GREATEST(reltuples, 0)::bigint FROM pg_class WHERE oid = 'videos'::regclass`).Scan(&n)
	return n, err
}

func interval(d time.Duration) string { return fmt.Sprintf("%d seconds", int64(d.Seconds())) }
