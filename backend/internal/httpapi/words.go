package httpapi

import (
	"encoding/json"
	"errors"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/google/uuid"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// Wave 2: saved words, FSRS flashcard reviews and the daily streak. The app writes all
// of these on the device first and syncs them here; every endpoint is idempotent.

var reLemma = regexp.MustCompile(`^[\p{L}\p{N}][\p{L}\p{N} '’.\-]{0,63}$`)

const (
	maxWordsPage      = 500
	maxReviewsPerPost = 200
	maxActivityDays   = 62
)

func lemmaParam(w http.ResponseWriter, r *http.Request) (string, bool) {
	l := strings.ToLower(strings.TrimSpace(chi.URLParam(r, "lemma")))
	if !reLemma.MatchString(l) || len(l) > 64 {
		writeErr(w, http.StatusBadRequest, "bad_lemma", "invalid word")
		return "", false
	}
	return l, true
}

// wordLimit is the caller's saved-word cap: 0 (none) for Premium.
func (s *Server) wordLimit(r *http.Request) (int, error) {
	p, err := s.Store.IsPremium(r.Context(), caller(r).ID, time.Now())
	if err != nil || p {
		return 0, err
	}
	return store.FreeSavedWords, nil
}

// getWords returns the words changed after the `since` cursor (tombstones included).
func (s *Server) getWords(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	since, err := strconv.ParseInt(q.Get("since"), 10, 64)
	if q.Get("since") == "" {
		since, err = 0, nil
	}
	if err != nil || since < 0 {
		writeErr(w, http.StatusBadRequest, "bad_cursor", "since must be a cursor from a previous response")
		return
	}
	limit := maxWordsPage
	if v, err := strconv.Atoi(q.Get("limit")); err == nil && v > 0 && v < limit {
		limit = v
	}
	c := caller(r)
	items, err := s.Store.WordsSince(r.Context(), c.ID, since, limit+1)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	more := len(items) > limit
	if more {
		items = items[:limit]
	}
	cursor := since
	if len(items) > 0 {
		cursor = items[len(items)-1].Rev
	}
	count, err := s.Store.CountWords(r.Context(), c.ID)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	wordCap, err := s.wordLimit(r)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	var capOut *int
	if wordCap > 0 {
		capOut = &wordCap
	}
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, map[string]any{
		"items": items, "cursor": strconv.FormatInt(cursor, 10), "has_more": more, "count": count, "limit": capOut,
	})
}

type putWordBody struct {
	Word     string          `json:"word"`
	Lang     string          `json:"lang"`
	Entry    json.RawMessage `json:"entry"`
	Sentence string          `json:"sentence"`
	VideoID  string          `json:"video_id"`
	At       float32         `json:"at"`
	SavedAt  *time.Time      `json:"saved_at"`
	// Legacy: the app's one-time upload of a word saved before sync existed
	// (grandfathered past the Free cap, see store.LegacyWordsWindow).
	Legacy bool `json:"legacy"`
}

func (s *Server) putWord(w http.ResponseWriter, r *http.Request) {
	lemma, ok := lemmaParam(w, r)
	if !ok {
		return
	}
	var b putWordBody
	if !decode(w, r, 16<<10, &b) {
		return
	}
	if b.Lang == "" {
		b.Lang = "vi"
	}
	switch {
	case !activeNativeLangs[b.Lang]:
		writeErr(w, http.StatusBadRequest, "bad_lang", "unsupported language")
		return
	case len(b.Word) > 64 || len(b.Sentence) > 1000:
		writeErr(w, http.StatusBadRequest, "bad_word", "word or sentence too long")
		return
	case b.VideoID != "" && !reVideoID.MatchString(b.VideoID):
		writeErr(w, http.StatusBadRequest, "bad_video_id", "invalid video id")
		return
	case b.At < 0 || b.At > 6*3600:
		writeErr(w, http.StatusBadRequest, "bad_at", "position out of range")
		return
	case len(b.Entry) > 8<<10 || (len(b.Entry) > 0 && !isJSONObject(b.Entry)):
		writeErr(w, http.StatusBadRequest, "bad_entry", "entry must be a small JSON object")
		return
	}
	now := time.Now()
	savedAt := now
	if b.SavedAt != nil && b.SavedAt.Before(now.Add(time.Hour)) && b.SavedAt.After(now.AddDate(-5, 0, 0)) {
		savedAt = *b.SavedAt
	}
	limit, err := s.wordLimit(r)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	word, err := s.Store.SaveWord(r.Context(), caller(r).ID, store.WordInput{
		Lemma: lemma, Lang: b.Lang, Word: b.Word, Entry: b.Entry, Sentence: b.Sentence, VideoID: b.VideoID, At: b.At, SavedAt: savedAt,
		Legacy: b.Legacy,
	}, limit)
	if errors.Is(err, store.ErrWordLimit) {
		writeErr(w, http.StatusForbidden, "word_limit", "Free accounts can keep "+strconv.Itoa(store.FreeSavedWords)+" words")
		return
	}
	if err != nil {
		s.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, word)
}

func isJSONObject(b json.RawMessage) bool {
	var m map[string]json.RawMessage
	return json.Unmarshal(b, &m) == nil
}

func (s *Server) deleteWord(w http.ResponseWriter, r *http.Request) {
	lemma, ok := lemmaParam(w, r)
	if !ok {
		return
	}
	if err := s.Store.DeleteWord(r.Context(), caller(r).ID, lemma); err != nil {
		s.internal(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

type reviewIn struct {
	ID         uuid.UUID  `json:"id"`
	Lemma      string     `json:"lemma"`
	Rating     int16      `json:"rating"`
	ReviewedAt time.Time  `json:"reviewed_at"`
	DurationMs *int32     `json:"duration_ms"`
	Card       store.Card `json:"card"`
}

// postReviews stores a batch of flashcard answers. Retried batches are no-ops (review
// ids are generated by the app); reviews that cannot be valid are counted as rejected.
func (s *Server) postReviews(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Reviews []reviewIn `json:"reviews"`
	}
	if !decode(w, r, 256<<10, &b) {
		return
	}
	if len(b.Reviews) > maxReviewsPerPost {
		writeErr(w, http.StatusRequestEntityTooLarge, "too_many_reviews", "at most 200 reviews per request")
		return
	}
	now := time.Now()
	out := make([]store.Review, 0, len(b.Reviews))
	rejected := 0
	for _, rv := range b.Reviews {
		lemma := strings.ToLower(strings.TrimSpace(rv.Lemma))
		if rv.ID == uuid.Nil || !reLemma.MatchString(lemma) || len(lemma) > 64 || rv.Rating < 1 || rv.Rating > 4 ||
			rv.ReviewedAt.Before(now.AddDate(-1, 0, 0)) {
			rejected++
			continue
		}
		at := rv.ReviewedAt
		if at.After(now) {
			at = now // the device clock runs ahead
		}
		if rv.DurationMs != nil && (*rv.DurationMs < 0 || *rv.DurationMs > 3_600_000) {
			rv.DurationMs = nil
		}
		out = append(out, store.Review{ID: rv.ID, Lemma: lemma, Rating: rv.Rating, ReviewedAt: at, DurationMs: rv.DurationMs, Card: rv.Card})
	}
	n, err := s.Store.ApplyReviews(r.Context(), caller(r).ID, out)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]int{"accepted": n, "rejected": rejected})
}

// ---------------------------------------------------------------- streak

// learnerToday is the learner's local date from their UTC offset in minutes (east of UTC).
func learnerToday(w http.ResponseWriter, raw string, now time.Time) (time.Time, bool) {
	off := 0
	if raw != "" {
		v, err := strconv.Atoi(raw)
		if err != nil || v < -14*60 || v > 14*60 {
			writeErr(w, http.StatusBadRequest, "bad_tz", "tz_offset must be minutes between -840 and 840")
			return time.Time{}, false
		}
		off = v
	}
	l := now.UTC().Add(time.Duration(off) * time.Minute)
	return time.Date(l.Year(), l.Month(), l.Day(), 0, 0, 0, 0, time.UTC), true
}

func (s *Server) writeStreak(w http.ResponseWriter, r *http.Request, today time.Time) {
	st, err := s.Store.GetStreak(r.Context(), caller(r).ID, today, today.AddDate(0, 0, -400))
	if err != nil {
		s.internal(w, r, err)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, st)
}

func (s *Server) getStreak(w http.ResponseWriter, r *http.Request) {
	today, ok := learnerToday(w, r.URL.Query().Get("tz_offset"), time.Now())
	if !ok {
		return
	}
	s.writeStreak(w, r, today)
}

// postActivity records the app's daily activity totals and returns the streak.
func (s *Server) postActivity(w http.ResponseWriter, r *http.Request) {
	var b struct {
		TZOffset *int `json:"tz_offset"`
		Days     []struct {
			Day       string `json:"day"`
			WatchSec  int32  `json:"watch_sec"`
			Reviews   int32  `json:"reviews"`
			Dictation int32  `json:"dictation"`
		} `json:"days"`
	}
	if !decode(w, r, 16<<10, &b) {
		return
	}
	if len(b.Days) > maxActivityDays {
		writeErr(w, http.StatusRequestEntityTooLarge, "too_many_days", "at most 62 days per request")
		return
	}
	raw := ""
	if b.TZOffset != nil {
		raw = strconv.Itoa(*b.TZOffset)
	}
	now := time.Now()
	today, ok := learnerToday(w, raw, now)
	if !ok {
		return
	}
	// A local day can be at most a day ahead of UTC (UTC+14); offline reports may be
	// a couple of months old.
	latest := time.Date(now.UTC().Year(), now.UTC().Month(), now.UTC().Day()+1, 0, 0, 0, 0, time.UTC)
	earliest := latest.AddDate(0, 0, -62)
	days := make([]store.ActivityDay, 0, len(b.Days))
	for _, d := range b.Days {
		t, err := time.Parse(time.DateOnly, d.Day)
		if err != nil || t.After(latest) || t.Before(earliest) || d.WatchSec < 0 || d.Reviews < 0 || d.Dictation < 0 {
			writeErr(w, http.StatusBadRequest, "bad_day", "invalid activity day "+clip(d.Day, 12))
			return
		}
		days = append(days, store.ActivityDay{Day: t, WatchSec: min(d.WatchSec, 86400), Reviews: min(d.Reviews, 100_000), Dictation: min(d.Dictation, 100_000)})
	}
	if err := s.Store.RecordActivity(r.Context(), caller(r).ID, days); err != nil {
		s.internal(w, r, err)
		return
	}
	s.writeStreak(w, r, today)
}
