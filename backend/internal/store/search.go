package store

import (
	"context"
	"strings"
	"time"
	"unicode"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

// Search ranking (plan "Tìm kiếm"): text relevance first, then how well the video fits
// the learner's level, then popularity. Weights sum to 1.
const (
	searchWText = 0.65
	searchWFit  = 0.20
	searchWPop  = 0.15
	// Transcript matches count for less than title/channel/description matches.
	searchTranscriptWeight = 0.35
	// Upper bound of matches ranked per source, so a very common word never turns a
	// query into a scan of the whole catalog.
	searchCandidateCap = 2000
)

// TSQueryMode says how the words of a query are combined.
type TSQueryMode int

const (
	// MatchAll needs every word (the default).
	MatchAll TSQueryMode = iota
	// MatchAny needs one word (fallback when nothing matches all of them).
	MatchAny
)

// maxQueryWords bounds the work of one query.
const maxQueryWords = 8

// QueryWords splits user input into lower-case words of letters and digits. Everything
// else is a separator, so the result is always safe to put in a tsquery: operators,
// quotes and backslashes from the user can never reach the query parser.
func QueryWords(q string) []string {
	words := strings.FieldsFunc(strings.ToLower(q), func(r rune) bool { return !unicode.IsLetter(r) && !unicode.IsNumber(r) })
	out := words[:0]
	for _, w := range words {
		if len([]rune(w)) > 40 {
			w = string([]rune(w)[:40])
		}
		out = append(out, w)
		if len(out) == maxQueryWords {
			break
		}
	}
	return out
}

// BuildTSQuery turns user input into to_tsquery syntax. The last word is a prefix
// ("trav" finds "travel") so results follow the typing; weights (e.g. "A") restrict
// matches to the given labels. Returns "" when the input has no words.
func BuildTSQuery(q string, mode TSQueryMode, weights string) string {
	words := QueryWords(q)
	if len(words) == 0 {
		return ""
	}
	op := " & "
	if mode == MatchAny {
		op = " | "
	}
	var b strings.Builder
	for i, w := range words {
		if i > 0 {
			b.WriteString(op)
		}
		b.WriteString(w)
		switch {
		case i == len(words)-1:
			b.WriteString(":*" + weights)
		case weights != "":
			b.WriteString(":" + weights)
		}
	}
	return b.String()
}

// SearchParams selects and pages search results.
type SearchParams struct {
	TSQuery   string  // from BuildTSQuery; empty with Topic set browses a topic
	Topic     int16   // 0 = any topic
	Level     float32 // the learner's level (level fit is part of the score)
	LevelBand float32 // > 0 keeps only videos within ±band of Level ("My level" filter)
	// Keyset cursor: results strictly after (AfterScore, AfterID) in rank order.
	AfterScore *float64
	AfterID    string
	Limit      int
}

// ScoredID is a ranked search hit.
type ScoredID struct {
	ID    string
	Score float64
}

// SearchVideos ranks ready, long-form videos for a query (and/or a topic). Hidden,
// rejected and still-processing videos, Shorts and channels the learner blocked never
// show up.
func (s *Store) SearchVideos(ctx context.Context, user uuid.UUID, p SearchParams) ([]ScoredID, error) {
	afterScore, afterID := 1e9, "" // first page: every score is below 1e9
	if p.AfterScore != nil {
		afterScore, afterID = *p.AfterScore, p.AfterID
	}
	var sql string
	if p.TSQuery == "" {
		// Topic browsing: strongest topic weight, then fit and popularity.
		sql = `
		WITH hits AS (
			SELECT v.id,
			       (0.5 * vt.weight
			        + 0.3 * GREATEST(0, 1 - abs(COALESCE(v.level, 5) - ($2::real + 0.3)) / 3)
			        + 0.2 * v.popularity)::float8 AS score
			FROM video_topics vt JOIN videos v ON v.id = vt.video_id
			WHERE vt.topic_id = $3 AND v.status = 'ready' AND v.duration_sec > 60
			  AND ($4::real = 0 OR COALESCE(v.level, 5) BETWEEN $2::real - $4::real AND $2::real + $4::real)
			  AND NOT EXISTS (SELECT 1 FROM video_feedback f JOIN videos b ON b.id = f.video_id
			                  WHERE f.user_id = $1 AND f.type = 'block_channel' AND b.channel_id = v.channel_id))
		SELECT id, score FROM hits
		WHERE (score, id) < ($5::float8, $6::text)
		ORDER BY score DESC, id DESC LIMIT $7`
	} else {
		sql = `
		WITH q AS (SELECT to_tsquery('english_unaccent', $8) AS tsq),
		cand AS (
			(SELECT s.video_id FROM video_search s, q WHERE s.meta_doc @@ q.tsq LIMIT $9)
			UNION
			(SELECT s.video_id FROM video_search s, q WHERE s.transcript_doc @@ q.tsq LIMIT $9)),
		hits AS (
			SELECT v.id,
			       ($10 * (ts_rank(s.meta_doc, q.tsq, 32) + $11 * ts_rank('{1,1,1,1}', s.transcript_doc, q.tsq, 1|32)) / (1 + $11)
			        + $12 * GREATEST(0, 1 - abs(COALESCE(v.level, 5) - ($2::real + 0.3)) / 3)
			        + $13 * v.popularity)::float8 AS score
			FROM cand JOIN video_search s ON s.video_id = cand.video_id
			JOIN videos v ON v.id = cand.video_id, q
			WHERE v.status = 'ready' AND v.duration_sec > 60
			  AND ($3::smallint = 0 OR EXISTS (SELECT 1 FROM video_topics vt WHERE vt.video_id = v.id AND vt.topic_id = $3))
			  AND ($4::real = 0 OR COALESCE(v.level, 5) BETWEEN $2::real - $4::real AND $2::real + $4::real)
			  AND NOT EXISTS (SELECT 1 FROM video_feedback f JOIN videos b ON b.id = f.video_id
			                  WHERE f.user_id = $1 AND f.type = 'block_channel' AND b.channel_id = v.channel_id))
		SELECT id, score FROM hits
		WHERE (score, id) < ($5::float8, $6::text)
		ORDER BY score DESC, id DESC LIMIT $7`
	}
	args := []any{user, p.Level, p.Topic, p.LevelBand, afterScore, afterID, p.Limit}
	if p.TSQuery != "" {
		args = append(args, p.TSQuery, searchCandidateCap, searchWText, searchTranscriptWeight, searchWFit, searchWPop)
	}
	rows, err := s.Pool.Query(ctx, sql, args...)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowToStructByPos[ScoredID])
}

// ChannelSummary is a channel with what the app shows about it in lists: its ready
// videos, their level range and main topic, and the caller's follow / mute state.
type ChannelSummary struct {
	ID              string     `json:"id"`
	Title           string     `json:"title"`
	Handle          *string    `json:"handle"`
	ThumbnailURL    string     `json:"thumbnail_url"`
	Description     string     `json:"description"`
	SubscriberCount int64      `json:"subscriber_count"`
	VideoCount      int        `json:"video_count"`
	LevelMin        float32    `json:"level_min"`
	LevelMax        float32    `json:"level_max"`
	TopicID         *int16     `json:"topic_id"`
	LatestVideoAt   *time.Time `json:"latest_video_at"`
	Following       bool       `json:"following"`
	Muted           bool       `json:"muted"`
	Score           float64    `json:"-"`
}

// channelSummarySQL selects ChannelSummary columns for channel c and user $1.
const channelSummarySQL = `
	c.id, c.title, c.handle, c.thumbnail_url, c.description, c.subscriber_count,
	st.n, COALESCE(st.lmin, 0), COALESCE(st.lmax, 0),
	(SELECT vt.topic_id FROM video_topics vt JOIN videos v3 ON v3.id = vt.video_id AND v3.status = 'ready'
	 WHERE v3.channel_id = c.id GROUP BY vt.topic_id ORDER BY sum(vt.weight) DESC, vt.topic_id LIMIT 1),
	st.latest, f.user_id IS NOT NULL, f.muted_at IS NOT NULL`

const channelSummaryJoins = `
	CROSS JOIN LATERAL (
		SELECT count(*)::int AS n, min(v2.level) AS lmin, max(v2.level) AS lmax, max(v2.published_at) AS latest
		FROM videos v2 WHERE v2.channel_id = c.id AND v2.status = 'ready') st
	LEFT JOIN follows f ON f.user_id = $1 AND f.channel_id = c.id`

func scanChannelSummary(r pgx.CollectableRow) (ChannelSummary, error) {
	var c ChannelSummary
	err := r.Scan(&c.ID, &c.Title, &c.Handle, &c.ThumbnailURL, &c.Description, &c.SubscriberCount, &c.VideoCount,
		&c.LevelMin, &c.LevelMax, &c.TopicID, &c.LatestVideoAt, &c.Following, &c.Muted)
	return c, err
}

// SearchChannels ranks active channels that have ready videos. Same keyset paging as
// SearchVideos.
func (s *Store) SearchChannels(ctx context.Context, user uuid.UUID, tsquery string, afterScore *float64, afterID string, limit int) ([]ChannelSummary, error) {
	if tsquery == "" {
		return []ChannelSummary{}, nil
	}
	as, aid := 1e9, ""
	if afterScore != nil {
		as, aid = *afterScore, afterID
	}
	rows, err := s.Pool.Query(ctx, `
		WITH q AS (SELECT to_tsquery('english_unaccent', $2) AS tsq),
		hits AS (
			SELECT c.id, (ts_rank(c.search_doc, q.tsq, 32) * (1 + ln(1 + c.subscriber_count) / 40))::float8 AS score
			FROM channels c, q
			WHERE c.search_doc @@ q.tsq AND c.status = 'active'
			  AND EXISTS (SELECT 1 FROM videos v WHERE v.channel_id = c.id AND v.status = 'ready')
			LIMIT $6)
		SELECT `+channelSummarySQL+`, h.score
		FROM hits h JOIN channels c ON c.id = h.id `+channelSummaryJoins+`
		WHERE (h.score, h.id) < ($3::float8, $4::text)
		ORDER BY h.score DESC, h.id DESC LIMIT $5`, user, tsquery, as, aid, limit, searchCandidateCap)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (ChannelSummary, error) {
		var c ChannelSummary
		err := r.Scan(&c.ID, &c.Title, &c.Handle, &c.ThumbnailURL, &c.Description, &c.SubscriberCount, &c.VideoCount,
			&c.LevelMin, &c.LevelMax, &c.TopicID, &c.LatestVideoAt, &c.Following, &c.Muted, &c.Score)
		return c, err
	})
}

// Suggestion is one typeahead entry.
type Suggestion struct {
	Kind string `json:"kind"` // video | channel
	ID   string `json:"id"`
	Text string `json:"text"`
}

// Suggest returns channel and video titles matching a prefix query (tsquery built with
// weight "A", i.e. titles only), most popular first. Not user-specific, so it can be cached.
func (s *Store) Suggest(ctx context.Context, tsquery string, limit int) ([]Suggestion, error) {
	if tsquery == "" {
		return []Suggestion{}, nil
	}
	rows, err := s.Pool.Query(ctx, `
		WITH q AS (SELECT to_tsquery('english_unaccent', $1) AS tsq)
		(SELECT 'channel', c.id, c.title FROM channels c, q
		 WHERE c.search_doc @@ q.tsq AND c.status = 'active'
		   AND EXISTS (SELECT 1 FROM videos v WHERE v.channel_id = c.id AND v.status = 'ready')
		 ORDER BY c.subscriber_count DESC, c.id LIMIT 3)
		UNION ALL
		(SELECT 'video', v.id, v.title FROM video_search s JOIN videos v ON v.id = s.video_id, q
		 WHERE s.meta_doc @@ q.tsq AND v.status = 'ready' AND v.duration_sec > 60
		 ORDER BY v.popularity DESC, v.id LIMIT $2)`, tsquery, limit)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowToStructByPos[Suggestion])
}
