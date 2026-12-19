package store

import (
	"context"

	"github.com/jackc/pgx/v5"
)

// ExportVideo is a ready video with the extra fields a static snapshot needs to rank
// on the device (web preview without a backend).
type ExportVideo struct {
	VideoCard
	Description  string            `json:"description"`
	Popularity   float32           `json:"popularity"`
	TopicWeights map[int16]float32 `json:"topic_weights"`
	// Channel page (wave 2): the static preview has no channel endpoint.
	ChannelDescription string `json:"channel_description"`
	ChannelSubscribers int64  `json:"channel_subscribers"`
}

// ExportReadyVideos lists every ready video for a static snapshot.
func (s *Store) ExportReadyVideos(ctx context.Context) ([]ExportVideo, error) {
	rows, err := s.db.Query(ctx, `
		SELECT `+cardColumns+`, v.description, v.popularity,
		       COALESCE((SELECT jsonb_object_agg(topic_id, weight) FROM video_topics WHERE video_id = v.id), '{}'),
		       c.description, c.subscriber_count
		FROM videos v
		JOIN channels c ON c.id = v.channel_id
		LEFT JOIN watch_progress wp ON false
		WHERE v.status = 'ready'
		ORDER BY v.ready_at DESC`)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (ExportVideo, error) {
		var e ExportVideo
		c := &e.VideoCard
		err := r.Scan(&c.ID, &c.Title, &c.ThumbnailURL, &c.DurationSec, &c.PublishedAt, &c.Level, &c.CEFR, &c.TopicIDs,
			&c.Channel.ID, &c.Channel.Title, &c.Channel.ThumbnailURL, &c.PositionSec, &c.Completed,
			&e.Description, &e.Popularity, &e.TopicWeights, &e.ChannelDescription, &e.ChannelSubscribers)
		return e, err
	})
}

// DictionaryDump returns every entry of a language and the form -> lemma map.
func (s *Store) DictionaryDump(ctx context.Context, lang string) (map[string]DictEntry, map[string]string, error) {
	rows, err := s.db.Query(ctx, `
		SELECT lemma, lang, ipa_us, ipa_uk, pos, meaning, definition, tip, audio_us, audio_uk, source
		FROM dictionary_entries WHERE lang = $1`, lang)
	if err != nil {
		return nil, nil, err
	}
	defer rows.Close() // a Scan error returns early: the connection must go back to the pool
	entries := map[string]DictEntry{}
	for rows.Next() {
		var e DictEntry
		if err := rows.Scan(&e.Lemma, &e.Lang, &e.IPAUS, &e.IPAUK, &e.POS, &e.Meaning, &e.Definition, &e.Tip, &e.AudioUS, &e.AudioUK, &e.Source); err != nil {
			return nil, nil, err
		}
		e.fillSlow()
		entries[e.Lemma] = e
	}
	if err := rows.Err(); err != nil {
		return nil, nil, err
	}
	frows, err := s.db.Query(ctx, `SELECT form, lemma FROM word_forms`)
	if err != nil {
		return nil, nil, err
	}
	defer frows.Close()
	forms := map[string]string{}
	for frows.Next() {
		var f, l string
		if err := frows.Scan(&f, &l); err != nil {
			return nil, nil, err
		}
		if _, ok := entries[l]; ok {
			forms[f] = l
		}
	}
	return entries, forms, frows.Err()
}
