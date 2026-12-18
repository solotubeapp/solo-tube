package httpapi

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/google/uuid"

	"github.com/solotubeapp/solo-tube/backend/internal/growth"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// ---------------------------------------------------------------- short share links (wave 3)

// Link kinds: what a share card points at.
const (
	linkVideo    = "video"    // a video at a moment
	linkSentence = "sentence" // one subtitle line of a video (story card)
	linkClip     = "clip"     // a clip, opened in the Clips feed
	linkWord     = "word"     // a dictionary word (word card), in its video when known
	linkStreak   = "streak"   // the creator's streak card
)

var reLinkID = regexp.MustCompile(`^[A-Za-z0-9]{6,16}$`)

// linkTarget is what a link opens. Only the fields of its kind are set; the server
// fills them from its own data (a sentence's start time, a streak's days).
type linkTarget struct {
	VideoID string `json:"video_id,omitempty"`
	T       int    `json:"t,omitempty"`
	Cue     *int   `json:"cue,omitempty"`
	ClipID  string `json:"clip_id,omitempty"`
	Word    string `json:"word,omitempty"`
	Lang    string `json:"lang,omitempty"`
	Days    int    `json:"days,omitempty"`
	Day     string `json:"day,omitempty"` // the streak's local date: each day's streak card is its own link
}

// linkPath is the app / web route a link opens (the same path in both).
func linkPath(kind string, t linkTarget) string {
	watch := func() string {
		p := "/watch/" + url.PathEscape(t.VideoID)
		if t.T > 0 {
			p += fmt.Sprintf("?t=%d", t.T)
		}
		return p
	}
	switch kind {
	case linkVideo, linkSentence:
		return watch()
	case linkClip:
		return "/clip/" + url.PathEscape(t.ClipID)
	case linkWord:
		if t.VideoID != "" {
			return watch()
		}
		return "/search?q=" + url.QueryEscape(t.Word)
	default: // streak: the app's home, where the friend can start their own
		return "/home"
	}
}

type linkResp struct {
	ID      string            `json:"id"`
	Kind    string            `json:"kind"`
	URL     string            `json:"url"`
	Path    string            `json:"path"`
	Target  json.RawMessage   `json:"target"`
	Preview store.LinkPreview `json:"preview"`
}

func (s *Server) linkResp(l store.ShortLink) (linkResp, error) {
	var t linkTarget
	if err := json.Unmarshal(l.Target, &t); err != nil {
		return linkResp{}, err
	}
	return linkResp{ID: l.ID, Kind: l.Kind, URL: s.Cfg.ShareBaseURL + "/s/" + l.ID, Path: linkPath(l.Kind, t), Target: l.Target, Preview: l.Preview}, nil
}

// postLink serves POST /v1/links: makes (or returns the caller's existing) short link
// for a share card. The body names the target; the server checks it exists and
// writes the preview text from its own data, so a link never carries made-up text.
//
//	{"kind":"sentence","video_id":"…","cue":12}       {"kind":"clip","clip_id":"…"}
//	{"kind":"video","video_id":"…","t":95}            {"kind":"streak","tz_offset":420}
//	{"kind":"word","word":"commute","video_id":"…","t":95}
func (s *Server) postLink(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Kind     string `json:"kind"`
		VideoID  string `json:"video_id"`
		T        *int   `json:"t"`
		Cue      *int   `json:"cue"`
		ClipID   string `json:"clip_id"`
		Word     string `json:"word"`
		Lang     string `json:"lang"`
		TZOffset *int   `json:"tz_offset"`
	}
	if !decode(w, r, 2<<10, &b) {
		return
	}
	c := caller(r)
	ctx := r.Context()
	lang := b.Lang
	if lang == "" {
		u, err := s.userLevel(r)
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
	t := linkTarget{}
	var p store.LinkPreview
	bad := func(code, msg string) { writeErr(w, http.StatusBadRequest, code, msg) }
	gone := func(msg string) { writeErr(w, http.StatusNotFound, "not_found", msg) }
	at := func() int {
		if b.T == nil || *b.T < 0 {
			return 0
		}
		return min(*b.T, 24*3600)
	}
	video := func() (store.VideoCard, bool) {
		if !reVideoID.MatchString(b.VideoID) {
			bad("bad_video_id", "invalid video id")
			return store.VideoCard{}, false
		}
		cards, err := s.Store.CardsByIDs(ctx, uuid.Nil, []string{b.VideoID})
		if err != nil {
			s.internal(w, r, err)
			return store.VideoCard{}, false
		}
		if len(cards) == 0 {
			gone("unknown video")
			return store.VideoCard{}, false
		}
		return cards[0], true
	}

	switch b.Kind {
	case linkVideo:
		v, ok := video()
		if !ok {
			return
		}
		t = linkTarget{VideoID: v.ID, T: at()}
		p = store.LinkPreview{Title: v.Title, Description: "Learn English with this video from " + v.Channel.Title + " on Solo Tube, with English and Vietnamese subtitles.", Image: v.ThumbnailURL}
	case linkSentence:
		if b.Cue == nil || *b.Cue < 0 {
			bad("bad_cue", "cue is required")
			return
		}
		v, ok := video()
		if !ok {
			return
		}
		cue, err := s.Store.CueForShare(ctx, v.ID, *b.Cue, lang)
		if errors.Is(err, store.ErrNotFound) {
			gone("unknown sentence")
			return
		}
		if err != nil {
			s.internal(w, r, err)
			return
		}
		t = linkTarget{VideoID: v.ID, Cue: b.Cue, T: int(math.Floor(cue.Start)), Lang: lang}
		src := "From “" + clip(v.Title, 120) + "” · " + v.Channel.Title
		desc := src + " · Learn English on Solo Tube"
		if cue.Native != "" {
			desc = clip(cue.Native, 240) + " · " + desc
		}
		p = store.LinkPreview{Title: "“" + clip(cue.EN, 200) + "”", Description: desc, Image: v.ThumbnailURL, Quote: cue.EN, Native: cue.Native, Source: src}
	case linkClip:
		id, err := uuid.Parse(b.ClipID)
		if err != nil {
			bad("bad_clip_id", "invalid clip id")
			return
		}
		clips, err := s.Store.ClipCardsByIDs(ctx, uuid.Nil, []uuid.UUID{id})
		if err != nil {
			s.internal(w, r, err)
			return
		}
		if len(clips) == 0 {
			gone("unknown clip")
			return
		}
		k := clips[0]
		title := k.Title
		if title == "" {
			title = k.Video.Title
		}
		t = linkTarget{ClipID: k.ID.String(), VideoID: k.VideoID, T: int(math.Floor(float64(k.StartSec)))}
		p = store.LinkPreview{Title: title, Description: "A clip from " + k.Video.Channel.Title + ". Learn English with bilingual subtitles on Solo Tube.", Image: k.Video.ThumbnailURL}
	case linkWord:
		word := strings.ToLower(strings.TrimSpace(b.Word))
		if word == "" || len(word) > 64 {
			bad("bad_word", "word is required")
			return
		}
		lemma, err := s.Store.LemmaOf(ctx, word)
		if err != nil {
			s.internal(w, r, err)
			return
		}
		if lemma == "" {
			lemma = word
		}
		e, err := s.Store.GetDictEntry(ctx, lemma, lang)
		if errors.Is(err, store.ErrNotFound) {
			gone("unknown word")
			return
		}
		if err != nil {
			s.internal(w, r, err)
			return
		}
		t = linkTarget{Word: e.Lemma, Lang: lang}
		p = store.LinkPreview{Title: e.Lemma + " — " + e.Meaning, Description: strings.TrimSpace(e.Definition + " Learn English words from real YouTube videos on Solo Tube."), Image: s.Cfg.ShareImageURL}
		if b.VideoID != "" {
			v, ok := video()
			if !ok {
				return
			}
			t.VideoID, t.T = v.ID, at()
			p.Image = v.ThumbnailURL
		}
	case linkStreak:
		raw := ""
		if b.TZOffset != nil {
			raw = fmt.Sprint(*b.TZOffset)
		}
		today, ok := learnerToday(w, raw, time.Now())
		if !ok {
			return
		}
		st, err := s.Store.GetStreak(ctx, c.ID, today, today)
		if err != nil {
			s.internal(w, r, err)
			return
		}
		t = linkTarget{Days: st.Current, Day: today.Format(time.DateOnly)}
		p.Title = "Learning English on Solo Tube"
		if st.Current > 0 {
			p.Title = fmt.Sprintf("A %d-day streak on Solo Tube", st.Current)
		}
		p.Description, p.Image = "Learn English with real YouTube videos, with English and Vietnamese subtitles.", s.Cfg.ShareImageURL
	default:
		bad("bad_kind", "unknown link kind")
		return
	}
	target, err := json.Marshal(t)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	l, err := s.Store.CreateShortLink(ctx, c.ID, b.Kind, target, b.Kind+":"+string(target), p)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	resp, err := s.linkResp(l)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, resp)
}

// linkCacheTTL: links never change, so a resolved link is cached in Redis.
const linkCacheTTL = 30 * time.Minute

// resolveLink loads a link through the Redis cache (ErrNotFound when unknown; unknown
// ids are cached briefly too, so a scan of random ids does not reach Postgres).
func (s *Server) resolveLink(ctx context.Context, id string) (store.ShortLink, error) {
	key := "sl:" + id
	if raw, err := s.Redis.Get(ctx, key).Bytes(); err == nil {
		if len(raw) == 0 {
			return store.ShortLink{}, store.ErrNotFound
		}
		var l store.ShortLink
		if json.Unmarshal(raw, &l) == nil {
			return l, nil
		}
	}
	l, err := s.Store.GetShortLink(ctx, id)
	if errors.Is(err, store.ErrNotFound) {
		s.Redis.Set(ctx, key, "", time.Minute)
		return l, err
	}
	if err != nil {
		return l, err
	}
	if raw, err := json.Marshal(l); err == nil {
		s.Redis.Set(ctx, key, raw, linkCacheTTL)
	}
	return l, nil
}

func (s *Server) clicks() *growth.Clicks { return &growth.Clicks{Redis: s.Redis, Store: s.Store} }

// getLink serves GET /v1/links/{id}: what a /s/<id> link opens. The app calls it when
// it is opened by a link; each call counts as an open.
func (s *Server) getLink(w http.ResponseWriter, r *http.Request) {
	id := chi.URLParam(r, "id")
	if !reLinkID.MatchString(id) {
		writeErr(w, http.StatusNotFound, "not_found", "unknown link")
		return
	}
	l, err := s.resolveLink(r.Context(), id)
	if errors.Is(err, store.ErrNotFound) {
		writeErr(w, http.StatusNotFound, "not_found", "unknown link")
		return
	}
	if err != nil {
		s.internal(w, r, err)
		return
	}
	resp, err := s.linkResp(l)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	s.clicks().Link(r.Context(), l.ID)
	w.Header().Set("Cache-Control", "private, max-age=3600")
	writeJSON(w, http.StatusOK, resp)
}
