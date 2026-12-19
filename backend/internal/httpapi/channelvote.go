package httpapi

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/go-chi/chi/v5"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/youtube"
)

// Profile > Channel vote (wave 3). Learners suggest YouTube channels and vote each week
// (up to store.VoteWeeklyLimit channels, one vote each, Monday to Sunday in Vietnam
// time). Guests see the board but must sign in to suggest or vote.

// ChannelVetter resolves a channel reference and checks it fits the catalog
// (*youtube.Client implements it).
type ChannelVetter interface {
	VetChannel(ctx context.Context, ref string) (youtube.Channel, youtube.Vetting, error)
}

const (
	voteBoardSize   = 20
	voteBoardTTL    = 15 * time.Second
	voteWinnersSize = 10
)

type voteScreen struct {
	WeekStart     string                    `json:"week_start"` // Monday, YYYY-MM-DD (Vietnam)
	EndsAt        time.Time                 `json:"ends_at"`
	WeeklyLimit   int                       `json:"weekly_limit"`
	VotesLeft     int                       `json:"votes_left"`
	TotalVotes    int                       `json:"total_votes"`
	CanVote       bool                      `json:"can_vote"` // false for guests
	AutoCheck     bool                      `json:"auto_check"`
	Candidates    []store.ChannelSuggestion `json:"candidates"`
	Winners       []store.ChannelSuggestion `json:"winners"`
	MySuggestions []store.ChannelSuggestion `json:"my_suggestions"`
}

type cachedBoard struct {
	Board   store.VoteBoard           `json:"board"`
	Winners []store.ChannelSuggestion `json:"winners"`
}

// voteBoard is the shared part of the screen, cached briefly so a busy week's
// leaderboard costs a few queries per instance, not per request.
func (s *Server) voteBoard(ctx context.Context, week time.Time) (cachedBoard, error) {
	key := "cvote:board:" + week.Format(time.DateOnly)
	var cb cachedBoard
	if b, err := s.Redis.Get(ctx, key).Bytes(); err == nil && json.Unmarshal(b, &cb) == nil {
		return cb, nil
	}
	board, err := s.Store.ChannelVoteBoard(ctx, week, voteBoardSize)
	if err != nil {
		return cb, err
	}
	winners, err := s.Store.ChannelVoteWinners(ctx, voteWinnersSize)
	if err != nil {
		return cb, err
	}
	cb = cachedBoard{Board: board, Winners: winners}
	if b, err := json.Marshal(cb); err == nil {
		s.Redis.Set(ctx, key, b, voteBoardTTL)
	}
	return cb, nil
}

func (s *Server) getChannelVote(w http.ResponseWriter, r *http.Request) {
	c := caller(r)
	now := time.Now()
	week := store.VoteWeek(now)
	cb, err := s.voteBoard(r.Context(), week)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	mine, used, err := s.Store.MyChannelVotes(r.Context(), week, c.ID)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	pending, err := s.Store.MyChannelSuggestions(r.Context(), c.ID, 5)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	// The learner's own votes are always shown, with fresh counts.
	voted := make(map[int64]store.ChannelSuggestion, len(mine))
	for _, m := range mine {
		voted[m.ID] = m
	}
	cands := make([]store.ChannelSuggestion, 0, len(cb.Board.Candidates)+len(mine))
	for _, cand := range cb.Board.Candidates {
		if m, ok := voted[cand.ID]; ok {
			cand.Votes, cand.Voted = max(m.Votes, cand.Votes), true
			delete(voted, cand.ID)
		}
		cand.Input = "" // someone else's raw text
		cands = append(cands, cand)
	}
	for _, m := range mine {
		if _, ok := voted[m.ID]; ok && m.Status == "open" {
			m.Input = ""
			cands = append(cands, m)
		}
	}
	for i := range cb.Winners {
		cb.Winners[i].Input = ""
	}
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, voteScreen{
		WeekStart: week.Format(time.DateOnly), EndsAt: week.AddDate(0, 0, 7), WeeklyLimit: store.VoteWeeklyLimit,
		VotesLeft: max(store.VoteWeeklyLimit-used, 0), TotalVotes: cb.Board.TotalVotes, CanVote: !c.Identity.Anonymous,
		AutoCheck: s.Vetter != nil, Candidates: cands, Winners: cb.Winners, MySuggestions: pending,
	})
}

func requireAccount(w http.ResponseWriter, r *http.Request) bool {
	if caller(r).Identity.Anonymous {
		writeErr(w, http.StatusForbidden, "sign_in_required", "sign in to suggest channels and vote")
		return false
	}
	return true
}

var (
	reHandle = regexp.MustCompile(`^@?[A-Za-z0-9._-]{3,30}$`)
	reLegacy = regexp.MustCompile(`^(c|user)/[A-Za-z0-9._-]{1,100}$`)
)

// errVideoLink marks a pasted video link (a common mistake) apart from other bad input.
var errVideoLink = errors.New("video link")

// parseChannelRef normalises what a learner pasted: a channel id, an @handle, or a
// youtube.com link to a channel. Returns the suggestion key and the reference to
// resolve with the Data API ("" when the API cannot resolve that form).
func parseChannelRef(in string) (key, resolve string, err error) {
	in = strings.TrimSpace(in)
	if len(in) > 300 || in == "" {
		return "", "", errors.New("empty or too long")
	}
	if reChannelID.MatchString(in) {
		return "id:" + in, in, nil
	}
	if !strings.Contains(in, "/") && !strings.Contains(in, ".") || strings.HasPrefix(in, "@") {
		if reHandle.MatchString(in) {
			h := "@" + strings.ToLower(strings.TrimPrefix(in, "@"))
			return h, h, nil
		}
		return "", "", errors.New("not a handle")
	}
	raw := in
	if !strings.Contains(raw, "://") {
		raw = "https://" + raw
	}
	u, perr := url.Parse(raw)
	if perr != nil {
		return "", "", perr
	}
	host := strings.TrimPrefix(strings.ToLower(u.Hostname()), "www.")
	host = strings.TrimPrefix(strings.TrimPrefix(host, "m."), "music.")
	if host == "youtu.be" {
		return "", "", errVideoLink
	}
	if host != "youtube.com" {
		return "", "", errors.New("not a youtube link")
	}
	p := strings.Trim(u.Path, "/")
	switch {
	case p == "watch" || strings.HasPrefix(p, "shorts/") || strings.HasPrefix(p, "live/") || strings.HasPrefix(p, "embed/"):
		return "", "", errVideoLink
	case strings.HasPrefix(p, "@"):
		h := strings.SplitN(p, "/", 2)[0]
		if !reHandle.MatchString(h) {
			return "", "", errors.New("bad handle")
		}
		h = strings.ToLower(h)
		return h, h, nil
	case strings.HasPrefix(p, "channel/"):
		id := strings.SplitN(strings.TrimPrefix(p, "channel/"), "/", 2)[0]
		if !reChannelID.MatchString(id) {
			return "", "", errors.New("bad channel id")
		}
		return "id:" + id, id, nil
	default:
		parts := strings.SplitN(p, "/", 3)
		if len(parts) >= 2 && reLegacy.MatchString(parts[0]+"/"+parts[1]) {
			return "url:" + strings.ToLower(parts[0]+"/"+parts[1]), "", nil // legacy URL: no API lookup
		}
		return "", "", errors.New("not a channel link")
	}
}

type suggestResponse struct {
	Suggestion store.ChannelSuggestion `json:"suggestion"`
	Existing   bool                    `json:"existing,omitempty"`
}

// vetMessages are what the app shows when a channel cannot be suggested.
var vetMessages = map[string]string{
	"not_english":   "Solo Tube adds English-language channels only.",
	"shorts_only":   "This channel posts mostly Shorts. Solo Tube needs longer videos.",
	"made_for_kids": "Channels made for kids can't be added.",
	"no_videos":     "This channel has no public videos yet.",
}

func (s *Server) postChannelSuggestion(w http.ResponseWriter, r *http.Request) {
	if !requireAccount(w, r) {
		return
	}
	var b struct {
		Input string `json:"input"`
	}
	if !decode(w, r, 2<<10, &b) {
		return
	}
	key, ref, err := parseChannelRef(b.Input)
	if errors.Is(err, errVideoLink) {
		writeErr(w, http.StatusUnprocessableEntity, "video_link", "That's a video link. Paste the channel's link instead.")
		return
	}
	if err != nil {
		writeErr(w, http.StatusUnprocessableEntity, "bad_link", "Paste a YouTube channel link, like youtube.com/@channel.")
		return
	}
	ctx := r.Context()
	if prev, err := s.Store.FindChannelSuggestion(ctx, key, nil); err == nil {
		s.writeExistingSuggestion(w, prev)
		return
	} else if !errors.Is(err, store.ErrNotFound) {
		s.internal(w, r, err)
		return
	}
	n := store.NewSuggestion{Ref: key, Input: clip(strings.TrimSpace(b.Input), 300), Status: "pending_review", SuggestedBy: caller(r).ID}
	if strings.HasPrefix(key, "@") {
		n.Handle = key
	} else if cid, ok := strings.CutPrefix(key, "id:"); ok {
		n.ChannelID = &cid
	}
	if s.Vetter != nil && ref != "" {
		// A handle resolved before maps straight to its suggestion: no second lookup.
		if cid, err := s.Redis.Get(ctx, "cvote:ref:"+key).Result(); err == nil && cid != "" {
			if prev, err := s.Store.FindChannelSuggestion(ctx, "id:"+cid, &cid); err == nil {
				s.writeExistingSuggestion(w, prev)
				return
			}
		}
		vctx, cancel := context.WithTimeout(ctx, 10*time.Second)
		ch, vet, err := s.Vetter.VetChannel(vctx, ref)
		cancel()
		switch {
		case errors.Is(err, youtube.ErrChannelNotFound):
			writeErr(w, http.StatusUnprocessableEntity, "channel_not_found", "We couldn't find that channel on YouTube.")
			return
		case err != nil:
			// YouTube unreachable or out of quota: keep the suggestion for review.
			s.Log.Warn("vet channel", "ref", ref, "err", err)
		default:
			id := ch.ID
			s.Redis.Set(ctx, "cvote:ref:"+key, id, 30*24*time.Hour)
			n.Ref, n.ChannelID, n.Handle, n.Title, n.Thumb, n.Subscribers = "id:"+id, &id, ch.Handle, ch.Title, ch.ThumbnailURL, ch.Subscribers
			if prev, err := s.Store.FindChannelSuggestion(ctx, n.Ref, &id); err == nil {
				s.writeExistingSuggestion(w, prev)
				return
			} else if !errors.Is(err, store.ErrNotFound) {
				s.internal(w, r, err)
				return
			}
			n.Status = "open"
			if !vet.OK {
				// Remembered as rejected so the same channel is not looked up again.
				n.Status, n.StatusReason = "rejected", vet.Reason
			}
		}
	}
	id := ""
	if n.ChannelID != nil {
		id = *n.ChannelID
	}
	in, err := s.Store.ChannelInCatalog(ctx, id, n.Handle)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	if in {
		writeErr(w, http.StatusConflict, "already_added", "This channel is already on Solo Tube.")
		return
	}
	sug, created, err := s.Store.SuggestChannel(ctx, n)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	if !created {
		s.writeExistingSuggestion(w, sug)
		return
	}
	if sug.Status == "rejected" {
		writeErr(w, http.StatusUnprocessableEntity, sug.StatusReason, vetMessages[sug.StatusReason])
		return
	}
	s.Redis.Del(ctx, "cvote:board:"+store.VoteWeek(time.Now()).Format(time.DateOnly))
	status := http.StatusCreated
	if sug.Status == "pending_review" {
		status = http.StatusAccepted
	}
	writeJSON(w, status, suggestResponse{Suggestion: sug})
}

func (s *Server) writeExistingSuggestion(w http.ResponseWriter, prev store.ChannelSuggestion) {
	prev.Input = ""
	switch prev.Status {
	case "won":
		writeErr(w, http.StatusConflict, "already_added", "This channel is already on Solo Tube.")
	case "rejected":
		msg := vetMessages[prev.StatusReason]
		if msg == "" {
			msg = "This channel can't be added to Solo Tube."
		}
		writeErr(w, http.StatusUnprocessableEntity, "rejected", msg)
	default:
		writeJSON(w, http.StatusOK, suggestResponse{Suggestion: prev, Existing: true})
	}
}

func suggestionParam(w http.ResponseWriter, r *http.Request) (int64, bool) {
	id, err := strconv.ParseInt(chi.URLParam(r, "id"), 10, 64)
	if err != nil || id <= 0 {
		writeErr(w, http.StatusBadRequest, "bad_id", "invalid suggestion id")
		return 0, false
	}
	return id, true
}

func (s *Server) putChannelVote(w http.ResponseWriter, r *http.Request)    { s.vote(w, r, true) }
func (s *Server) deleteChannelVote(w http.ResponseWriter, r *http.Request) { s.vote(w, r, false) }

func (s *Server) vote(w http.ResponseWriter, r *http.Request, on bool) {
	if !requireAccount(w, r) {
		return
	}
	id, ok := suggestionParam(w, r)
	if !ok {
		return
	}
	week := store.VoteWeek(time.Now())
	var res store.VoteResult
	var err error
	if on {
		res, err = s.Store.VoteChannel(r.Context(), week, caller(r).ID, id, store.VoteWeeklyLimit)
	} else {
		res, err = s.Store.UnvoteChannel(r.Context(), week, caller(r).ID, id, store.VoteWeeklyLimit)
	}
	switch {
	case errors.Is(err, store.ErrNotFound):
		writeErr(w, http.StatusNotFound, "not_found", "unknown suggestion")
	case errors.Is(err, store.ErrVoteClosed):
		writeErr(w, http.StatusConflict, "closed", "Voting for this channel has closed.")
	case errors.Is(err, store.ErrVoteLimit):
		writeErr(w, http.StatusConflict, "vote_limit", "You've used your 3 votes this week.")
	case err != nil:
		s.internal(w, r, err)
	default:
		writeJSON(w, http.StatusOK, res)
	}
}

// postVideoUnavailable records that YouTube refused to play a video for this learner;
// the metadata refresh rechecks it next and hides it when YouTube confirms.
func (s *Server) postVideoUnavailable(w http.ResponseWriter, r *http.Request) {
	id, ok := videoParam(w, r)
	if !ok {
		return
	}
	var b struct {
		Reason string `json:"reason"`
	}
	if !decode(w, r, 1<<10, &b) {
		return
	}
	switch b.Reason {
	case "removed", "private", "embed_disabled", "region", "unknown":
	default:
		writeErr(w, http.StatusBadRequest, "bad_reason", "unknown reason")
		return
	}
	queued, err := s.Store.ReportVideoUnavailable(r.Context(), caller(r).ID, id, b.Reason)
	if errors.Is(err, store.ErrNotFound) {
		writeErr(w, http.StatusNotFound, "not_found", "unknown video")
		return
	}
	if err != nil {
		s.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusAccepted, map[string]bool{"recheck_queued": queued})
}
