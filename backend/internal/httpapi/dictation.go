package httpapi

import (
	"errors"
	"net/http"
	"regexp"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// Dictation (wave 2). The app counts finished sentences on the device first (works
// offline and in the static preview) and mirrors them here, so the Free limit holds
// across devices and reinstalls. Days are the learner's local calendar days.

// DictationFreePerDay is the Free plan's daily number of dictation sentences.
const DictationFreePerDay = 5

var reDictationKey = regexp.MustCompile(`^[A-Za-z0-9_-]{11}:[0-9]{1,6}$`)

type dictationDay struct {
	Day     string `json:"day"`
	Used    int    `json:"used"`
	Limit   int    `json:"limit"` // 0 = unlimited (Premium)
	Premium bool   `json:"premium"`
}

// dictationDayParam parses a local calendar day; it must be within a day of the
// server's UTC date (time zones span UTC-12 to UTC+14).
func dictationDayParam(v string) (time.Time, bool) {
	d, err := time.Parse(time.DateOnly, v)
	if err != nil {
		return time.Time{}, false
	}
	today := time.Now().UTC().Truncate(24 * time.Hour)
	if d.Before(today.AddDate(0, 0, -1)) || d.After(today.AddDate(0, 0, 1)) {
		return time.Time{}, false
	}
	return d, true
}

func (s *Server) dictationLimit(r *http.Request) (limit int, premium bool, err error) {
	premium, err = s.Store.IsPremium(r.Context(), caller(r).ID, time.Now())
	if err != nil || premium {
		return 0, premium, err
	}
	return DictationFreePerDay, false, nil
}

func (s *Server) getDictationToday(w http.ResponseWriter, r *http.Request) {
	day, ok := dictationDayParam(r.URL.Query().Get("day"))
	if !ok {
		writeErr(w, http.StatusBadRequest, "bad_day", "day must be the local date (YYYY-MM-DD)")
		return
	}
	limit, premium, err := s.dictationLimit(r)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	used, err := s.Store.DictationUsed(r.Context(), caller(r).ID, day)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	w.Header().Set("Cache-Control", "private, no-store")
	writeJSON(w, http.StatusOK, dictationDay{Day: day.Format(time.DateOnly), Used: used, Limit: limit, Premium: premium})
}

func (s *Server) postDictationDone(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Day     string `json:"day"`
		Key     string `json:"key"` // <video id>:<cue id>
		Correct int    `json:"correct"`
		Total   int    `json:"total"`
	}
	if !decode(w, r, 2<<10, &b) {
		return
	}
	day, ok := dictationDayParam(b.Day)
	if !ok {
		writeErr(w, http.StatusBadRequest, "bad_day", "day must be the local date (YYYY-MM-DD)")
		return
	}
	if !reDictationKey.MatchString(b.Key) || b.Total < 0 || b.Total > 200 || b.Correct < 0 || b.Correct > b.Total {
		writeErr(w, http.StatusBadRequest, "bad_request", "invalid dictation result")
		return
	}
	limit, premium, err := s.dictationLimit(r)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	used, err := s.Store.RecordDictation(r.Context(), caller(r).ID, day, b.Key, b.Correct, b.Total, limit)
	out := dictationDay{Day: day.Format(time.DateOnly), Used: used, Limit: limit, Premium: premium}
	if errors.Is(err, store.ErrDictationLimit) {
		writeJSON(w, http.StatusForbidden, map[string]any{
			"error": map[string]string{"code": "dictation_limit", "message": "today's free dictation sentences are used up"},
			"today": out,
		})
		return
	}
	if err != nil {
		s.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, out)
}

// getDictationSources lists the videos the learner watched recently; the app picks
// dictation sentences from their subtitles (and from saved words' sentences).
func (s *Server) getDictationSources(w http.ResponseWriter, r *http.Request) {
	cards, err := s.Store.RecentlyWatched(r.Context(), caller(r).ID, 8)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	w.Header().Set("Cache-Control", "private, max-age=60")
	writeJSON(w, http.StatusOK, map[string]any{"items": cards})
}
