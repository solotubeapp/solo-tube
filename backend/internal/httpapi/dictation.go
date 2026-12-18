package httpapi

import (
	"errors"
	"net/http"
	"regexp"
	"strconv"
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

// dictationOffset parses the device's UTC offset in minutes east of UTC. The server
// counts days in the learner's stored offset (store.RecordDictation), which adopts
// this one at most every store.DictationTZChangeEvery.
func dictationOffset(w http.ResponseWriter, raw string) (int, bool) {
	v, err := strconv.Atoi(raw)
	if err != nil || v < store.MinUTCOffset || v > store.MaxUTCOffset {
		writeErr(w, http.StatusBadRequest, "bad_tz", "tz_offset must be the UTC offset in minutes (-720 to 840)")
		return 0, false
	}
	return v, true
}

// dictationReportedDay parses the optional local day a completion was made on.
func dictationReportedDay(w http.ResponseWriter, v string) (time.Time, bool) {
	if v == "" {
		return time.Time{}, true
	}
	d, err := time.Parse(time.DateOnly, v)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "bad_day", "day must be the local date (YYYY-MM-DD)")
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
	off, ok := dictationOffset(w, r.URL.Query().Get("tz_offset"))
	if !ok {
		return
	}
	limit, premium, err := s.dictationLimit(r)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	day, used, err := s.Store.DictationToday(r.Context(), caller(r).ID, time.Now(), off)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	w.Header().Set("Cache-Control", "private, no-store")
	writeJSON(w, http.StatusOK, dictationDay{Day: day.Format(time.DateOnly), Used: used, Limit: limit, Premium: premium})
}

// postDictationDone records a finished sentence. The day it counts on is decided by
// the server (store.RecordDictation); `day` only lets a completion sent late (the
// device was offline) count on yesterday.
func (s *Server) postDictationDone(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Day      string `json:"day"`
		TZOffset *int   `json:"tz_offset"`
		Key      string `json:"key"` // <video id>:<cue id>
		Correct  int    `json:"correct"`
		Total    int    `json:"total"`
	}
	if !decode(w, r, 2<<10, &b) {
		return
	}
	raw := ""
	if b.TZOffset != nil {
		raw = strconv.Itoa(*b.TZOffset)
	}
	off, ok := dictationOffset(w, raw)
	if !ok {
		return
	}
	reported, ok := dictationReportedDay(w, b.Day)
	if !ok {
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
	day, used, err := s.Store.RecordDictation(r.Context(), caller(r).ID, time.Now(), off, reported, b.Key, b.Correct, b.Total, limit)
	if errors.Is(err, store.ErrDictationDay) {
		writeErr(w, http.StatusBadRequest, "bad_day", "day must be today or yesterday")
		return
	}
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
