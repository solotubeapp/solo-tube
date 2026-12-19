package httpapi

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"regexp"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/go-chi/chi/v5"
	"github.com/google/uuid"

	"github.com/solotubeapp/solo-tube/backend/internal/explain"
	"github.com/solotubeapp/solo-tube/backend/internal/ids"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// AI explain (wave 2). Signed-in learners only (guests get the sign-in prompt).
// Free: ExplainFreeUses lifetime uses per account, 1 use = 1 line + up to
// ExplainFreeFollowups follow-ups. Premium: a hidden daily cap.
const (
	ExplainFreeUses         = 5
	ExplainFreeFollowups    = 2
	ExplainPremiumFollowups = 10
	ExplainPremiumDailyCap  = 100
	// Words of one line a learner can ask about within one session (one use). Answers
	// are cached for everybody, so this only bounds model calls per session.
	ExplainMaxFocusWords = 12
)

var reIdemKey = regexp.MustCompile(`^[A-Za-z0-9_-]{8,64}$`)

type explainQuota struct {
	Premium   bool `json:"premium"`
	FreeLimit int  `json:"free_limit"`
	FreeUsed  int  `json:"free_used"`
	FreeLeft  int  `json:"free_left"`
}

type explainFollowupOut struct {
	Question string                 `json:"q"`
	Answer   explain.FollowupAnswer `json:"answer"`
}

type explainOut struct {
	ID            uuid.UUID            `json:"id"`
	VideoID       string               `json:"video_id"`
	Cue           int                  `json:"cue"`
	Focus         string               `json:"focus"`
	Sentence      string               `json:"sentence"`
	Translation   string               `json:"translation"`
	Answer        explain.Answer       `json:"answer"`
	Followups     []explainFollowupOut `json:"followups"`
	FollowupsLeft int                  `json:"followups_left"`
	Quota         explainQuota         `json:"quota"`
}

func (s *Server) explainQuotaOf(r *http.Request) (explainQuota, error) {
	ctx, user := r.Context(), caller(r).ID
	premium, err := s.premium(r)
	if err != nil {
		return explainQuota{}, err
	}
	used, err := s.Store.ExplainFreeUsed(ctx, user)
	if err != nil {
		return explainQuota{}, err
	}
	return explainQuota{Premium: premium, FreeLimit: ExplainFreeUses, FreeUsed: used, FreeLeft: max(0, ExplainFreeUses-used)}, nil
}

func maxFollowups(premium bool) int {
	if premium {
		return ExplainPremiumFollowups
	}
	return ExplainFreeFollowups
}

// sessionAnswer is the session's answer about focus, if it has one: the first answer
// when it was made for focus, or one kept for another word of the line.
func sessionAnswer(e store.ExplainSession, focus string) (json.RawMessage, bool) {
	if focus == e.Focus {
		return e.Answer, true
	}
	a, ok := e.FocusAnswers[focus]
	return a, ok
}

// writeExplain sends session e showing its answer about focus (the first answer if
// it has none for focus).
func (s *Server) writeExplain(w http.ResponseWriter, r *http.Request, e store.ExplainSession, focus string, q explainQuota) {
	answer, ok := sessionAnswer(e, focus)
	if !ok {
		answer, focus = e.Answer, e.Focus
	}
	out := explainOut{ID: e.ID, VideoID: e.VideoID, Cue: e.CueID, Focus: focus, Sentence: e.Sentence, Translation: e.Translation,
		Followups: make([]explainFollowupOut, 0, len(e.Followups)), Quota: q}
	if err := json.Unmarshal(answer, &out.Answer); err != nil {
		s.internal(w, r, err)
		return
	}
	for _, f := range e.Followups {
		var a explain.FollowupAnswer
		if err := json.Unmarshal(f.Answer, &a); err != nil {
			s.internal(w, r, err)
			return
		}
		out.Followups = append(out.Followups, explainFollowupOut{Question: f.Question, Answer: a})
	}
	out.FollowupsLeft = max(0, maxFollowups(q.Premium)-len(e.Followups))
	w.Header().Set("Cache-Control", "private, no-store")
	writeJSON(w, http.StatusOK, out)
}

// explainUser rejects guests and returns the caller's id.
func (s *Server) explainUser(w http.ResponseWriter, r *http.Request) (uuid.UUID, bool) {
	c := caller(r)
	if c.Identity.Anonymous {
		writeErr(w, http.StatusForbidden, "sign_in_required", "sign in to use AI explain")
		return uuid.Nil, false
	}
	if s.Explain == nil {
		writeErr(w, http.StatusServiceUnavailable, "explain_unavailable", "AI explain is not available right now")
		return uuid.Nil, false
	}
	return c.ID, true
}

func (s *Server) getExplainQuota(w http.ResponseWriter, r *http.Request) {
	c := caller(r)
	if c.Identity.Anonymous {
		writeJSON(w, http.StatusOK, explainQuota{FreeLimit: ExplainFreeUses, FreeLeft: ExplainFreeUses})
		return
	}
	q, err := s.explainQuotaOf(r)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	w.Header().Set("Cache-Control", "private, no-store")
	writeJSON(w, http.StatusOK, q)
}

func (s *Server) postExplain(w http.ResponseWriter, r *http.Request) {
	var b struct {
		VideoID        string   `json:"video_id"`
		Cue            *int     `json:"cue"`
		At             *float64 `json:"at"`
		Focus          string   `json:"focus"`
		Lang           string   `json:"lang"`
		IdempotencyKey string   `json:"idempotency_key"`
	}
	if !decode(w, r, 4<<10, &b) {
		return
	}
	if !reVideoID.MatchString(b.VideoID) {
		writeErr(w, http.StatusBadRequest, "bad_video_id", "invalid video id")
		return
	}
	if !reIdemKey.MatchString(b.IdempotencyKey) {
		writeErr(w, http.StatusBadRequest, "bad_idempotency_key", "idempotency_key must be 8-64 letters, digits, - or _")
		return
	}
	if (b.Cue == nil) == (b.At == nil) || (b.Cue != nil && *b.Cue < 0) || (b.At != nil && *b.At < 0) {
		writeErr(w, http.StatusBadRequest, "bad_line", "give either cue or at")
		return
	}
	uid, ok := s.explainUser(w, r)
	if !ok {
		return
	}
	ctx := r.Context()
	lang := b.Lang
	if lang == "" {
		u, err := s.Store.GetUser(ctx, uid)
		if err != nil {
			s.internal(w, r, err)
			return
		}
		lang = u.NativeLang
	}
	if !activeNativeLangs[lang] {
		writeErr(w, http.StatusBadRequest, "bad_lang", "unsupported language")
		return
	}
	in, err := s.Explain.LoadVideo(ctx, b.VideoID, lang)
	if err == nil {
		cue, at := -1, 0.0
		if b.Cue != nil {
			cue = *b.Cue
		} else {
			at = *b.At
		}
		in, err = explain.Locate(in, cue, at)
	}
	if errors.Is(err, explain.ErrNoLine) {
		writeErr(w, http.StatusNotFound, "not_found", "no such subtitle line")
		return
	}
	if err != nil {
		s.internal(w, r, err)
		return
	}
	in.Focus = explain.NormalizeFocus(b.Focus)
	line := in.Line()
	if !explain.InSentence(in.Focus, line.EN) {
		in.Focus = "" // not a word of this line: explain the line
	}

	q, err := s.explainQuotaOf(r)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	// A retry, the same line opened again, or another word of it: one use = one line
	// (plus its follow-ups), so nothing is counted.
	if e, err := s.Store.FindExplainSession(ctx, uid, b.IdempotencyKey, b.VideoID, line.ID, lang); err == nil {
		s.explainInSession(w, r, e, in, q)
		return
	} else if !errors.Is(err, store.ErrNotFound) {
		s.internal(w, r, err)
		return
	}
	if q.Premium {
		day := time.Now().UTC().Truncate(24 * time.Hour)
		n, err := s.Store.ExplainSessionsSince(ctx, uid, day)
		if err != nil {
			s.internal(w, r, err)
			return
		}
		if n >= ExplainPremiumDailyCap {
			writeErr(w, http.StatusTooManyRequests, "explain_daily_cap", "you have explained a lot of sentences today, try again tomorrow")
			return
		}
	} else if q.FreeLeft <= 0 {
		writeErr(w, http.StatusForbidden, "explain_limit", "free AI explain uses are used up")
		return
	}

	ab, ok := s.firstAnswer(w, r, in)
	if !ok {
		return
	}
	e, created, err := s.Store.CreateExplainSession(ctx, store.ExplainSession{
		ID: ids.New(), UserID: uid, IdempotencyKey: b.IdempotencyKey, VideoID: b.VideoID, CueID: line.ID, Focus: in.Focus,
		Lang: lang, Sentence: line.EN, Translation: line.TR, Answer: ab, Free: !q.Premium,
	}, ExplainFreeUses)
	if errors.Is(err, store.ErrExplainLimit) {
		writeErr(w, http.StatusForbidden, "explain_limit", "free AI explain uses are used up")
		return
	}
	if err != nil {
		s.internal(w, r, err)
		return
	}
	if created && !q.Premium {
		q.FreeUsed++
		q.FreeLeft = max(0, q.FreeLimit-q.FreeUsed)
	}
	if !created {
		// A concurrent request opened this line first (maybe about another word):
		// keep this answer in that session. That request spent the use, so the quota
		// shown is read again rather than the one from before it.
		if q, err = s.explainQuotaOf(r); err != nil {
			s.internal(w, r, err)
			return
		}
		if _, ok := sessionAnswer(e, in.Focus); !ok {
			if e2, err := s.Store.AddExplainFocus(ctx, uid, e.ID, in.Focus, ab, ExplainMaxFocusWords); err == nil {
				e = e2
			} else if !errors.Is(err, store.ErrFocusLimit) {
				s.internal(w, r, err)
				return
			}
		}
	}
	s.writeExplain(w, r, e, in.Focus, q)
}

// firstAnswer returns the shared first answer for in, writing the error response
// when there is none.
func (s *Server) firstAnswer(w http.ResponseWriter, r *http.Request, in explain.Input) (json.RawMessage, bool) {
	answer, err := s.Explain.First(r.Context(), in)
	if err != nil {
		if !errors.Is(err, context.Canceled) {
			s.Log.Error("explain", "err", err, "video", in.VideoID, "cue", in.Line().ID)
			writeErr(w, http.StatusServiceUnavailable, "explain_unavailable", "AI explain is busy, try again in a moment")
		}
		return nil, false
	}
	ab, err := json.Marshal(answer)
	if err != nil {
		s.internal(w, r, err)
		return nil, false
	}
	return ab, true
}

// explainInSession answers within the learner's existing session on the line: the
// answer it has about in.Focus, or (another word of the line) a new one kept in the
// session. No Free use and no Premium daily count: it is the same line. Past
// ExplainMaxFocusWords words the session's first answer is shown.
func (s *Server) explainInSession(w http.ResponseWriter, r *http.Request, e store.ExplainSession, in explain.Input, q explainQuota) {
	if _, ok := sessionAnswer(e, in.Focus); ok || len(e.FocusAnswers) >= ExplainMaxFocusWords {
		s.writeExplain(w, r, e, in.Focus, q)
		return
	}
	ab, ok := s.firstAnswer(w, r, in)
	if !ok {
		return
	}
	e2, err := s.Store.AddExplainFocus(r.Context(), e.UserID, e.ID, in.Focus, ab, ExplainMaxFocusWords)
	if err != nil && !errors.Is(err, store.ErrFocusLimit) {
		s.internal(w, r, err)
		return
	}
	s.writeExplain(w, r, e2, in.Focus, q)
}

func (s *Server) postExplainFollowup(w http.ResponseWriter, r *http.Request) {
	id, err := uuid.Parse(chi.URLParam(r, "id"))
	if err != nil {
		writeErr(w, http.StatusBadRequest, "bad_id", "invalid explanation id")
		return
	}
	var b struct {
		Question       string `json:"question"`
		IdempotencyKey string `json:"idempotency_key"`
		Focus          string `json:"focus"` // the word whose answer the learner is reading
	}
	if !decode(w, r, 4<<10, &b) {
		return
	}
	b.Question = strings.Join(strings.Fields(b.Question), " ")
	if b.Question == "" || utf8.RuneCountInString(b.Question) > explain.MaxQuestionRunes {
		writeErr(w, http.StatusBadRequest, "bad_question", "question must be 1-300 characters")
		return
	}
	if !reIdemKey.MatchString(b.IdempotencyKey) {
		writeErr(w, http.StatusBadRequest, "bad_idempotency_key", "idempotency_key must be 8-64 letters, digits, - or _")
		return
	}
	uid, ok := s.explainUser(w, r)
	if !ok {
		return
	}
	ctx := r.Context()
	e, err := s.Store.GetExplainSession(ctx, uid, id)
	if errors.Is(err, store.ErrNotFound) {
		writeErr(w, http.StatusNotFound, "not_found", "explanation not found")
		return
	}
	if err != nil {
		s.internal(w, r, err)
		return
	}
	q, err := s.explainQuotaOf(r)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	// Follow-ups belong to the session (the line); they are asked in the context of
	// the answer on screen.
	focus := explain.NormalizeFocus(b.Focus)
	shown, ok := sessionAnswer(e, focus)
	if !ok {
		shown, focus = e.Answer, e.Focus
	}
	for _, f := range e.Followups {
		if f.Key == b.IdempotencyKey {
			s.writeExplain(w, r, e, focus, q) // retry of a stored follow-up
			return
		}
	}
	limit := maxFollowups(q.Premium)
	if len(e.Followups) >= limit {
		writeErr(w, http.StatusForbidden, "followup_limit", "no follow-up questions left for this sentence")
		return
	}
	in, err := s.Explain.LoadVideo(ctx, e.VideoID, e.Lang)
	if err == nil {
		in, err = explain.Locate(in, e.CueID, 0)
	}
	if errors.Is(err, explain.ErrNoLine) {
		writeErr(w, http.StatusNotFound, "not_found", "the subtitle line is gone")
		return
	}
	if err != nil {
		s.internal(w, r, err)
		return
	}
	var first explain.Answer
	if err := json.Unmarshal(shown, &first); err != nil {
		s.internal(w, r, err)
		return
	}
	history := make([]explain.Turn, 0, len(e.Followups))
	for _, f := range e.Followups {
		var a explain.FollowupAnswer
		if json.Unmarshal(f.Answer, &a) == nil {
			history = append(history, explain.Turn{Question: f.Question, Answer: a})
		}
	}
	fa, _, err := s.Explain.Explainer.FollowUp(ctx, in, first, history, b.Question)
	if err != nil {
		if errors.Is(err, context.Canceled) {
			return
		}
		s.Log.Error("explain followup", "err", err, "session", id)
		writeErr(w, http.StatusServiceUnavailable, "explain_unavailable", "AI explain is busy, try again in a moment")
		return
	}
	ab, err := json.Marshal(fa)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	fus, err := s.Store.AppendExplainFollowup(ctx, uid, id, store.ExplainFollowup{Key: b.IdempotencyKey, Question: b.Question, Answer: ab, At: time.Now().UTC()}, limit)
	if errors.Is(err, store.ErrFollowupLimit) {
		writeErr(w, http.StatusForbidden, "followup_limit", "no follow-up questions left for this sentence")
		return
	}
	if err != nil {
		s.internal(w, r, err)
		return
	}
	e.Followups = fus
	s.writeExplain(w, r, e, focus, q)
}
