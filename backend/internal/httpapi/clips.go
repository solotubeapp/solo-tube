package httpapi

import (
	"errors"
	"net/http"

	"github.com/go-chi/chi/v5"
	"github.com/google/uuid"

	"github.com/solotubeapp/solo-tube/backend/internal/feed"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// ---------------------------------------------------------------- clips (wave 2)

const clipPageSize = 10 // clips are watched one at a time: small pages, fast first paint

func clipParam(w http.ResponseWriter, r *http.Request) (uuid.UUID, bool) {
	id, err := uuid.Parse(chi.URLParam(r, "id"))
	if err != nil {
		writeErr(w, http.StatusBadRequest, "bad_clip_id", "invalid clip id")
		return uuid.Nil, false
	}
	return id, true
}

// getClipFeed serves GET /v1/clips/feed/{for_you|following}?cursor=
func (s *Server) getClipFeed(w http.ResponseWriter, r *http.Request) {
	c := caller(r)
	cursor := clip(r.URL.Query().Get("cursor"), 200)
	var (
		page feed.ClipPage
		err  error
	)
	switch chi.URLParam(r, "tab") {
	case "for_you":
		u, uerr := s.userLevel(r)
		if uerr != nil {
			s.internal(w, r, uerr)
			return
		}
		page, err = s.Feed.ClipsForYou(r.Context(), c.ID, u.Level, cursor, clipPageSize)
	case "following":
		page, err = s.Feed.ClipsFollowing(r.Context(), c.ID, cursor, clipPageSize)
	default:
		writeErr(w, http.StatusNotFound, "unknown_tab", "unknown clips tab")
		return
	}
	if err != nil {
		if errors.Is(err, feed.ErrBadCursor) {
			writeErr(w, http.StatusBadRequest, "bad_cursor", "invalid cursor")
			return
		}
		s.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, page)
}

// getSavedClips serves GET /v1/clips/saved?cursor= (most recently saved first).
func (s *Server) getSavedClips(w http.ResponseWriter, r *http.Request) {
	page, err := s.Feed.SavedClips(r.Context(), caller(r).ID, clip(r.URL.Query().Get("cursor"), 200), pageSize)
	if err != nil {
		if errors.Is(err, feed.ErrBadCursor) {
			writeErr(w, http.StatusBadRequest, "bad_cursor", "invalid cursor")
			return
		}
		s.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, page)
}

// putSavedClip serves PUT /v1/clips/{id}/save (idempotent: the app replays it from
// its offline queue).
func (s *Server) putSavedClip(w http.ResponseWriter, r *http.Request) {
	id, ok := clipParam(w, r)
	if !ok {
		return
	}
	if err := s.Store.SaveClip(r.Context(), caller(r).ID, id); err != nil {
		if errors.Is(err, store.ErrNotFound) {
			writeErr(w, http.StatusNotFound, "not_found", "unknown clip")
			return
		}
		s.internal(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// deleteSavedClip serves DELETE /v1/clips/{id}/save (idempotent).
func (s *Server) deleteSavedClip(w http.ResponseWriter, r *http.Request) {
	id, ok := clipParam(w, r)
	if !ok {
		return
	}
	if err := s.Store.UnsaveClip(r.Context(), caller(r).ID, id); err != nil {
		s.internal(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// getVideoClips serves GET /v1/videos/{id}/clips (the clips of one video, in order).
func (s *Server) getVideoClips(w http.ResponseWriter, r *http.Request) {
	id, ok := videoParam(w, r)
	if !ok {
		return
	}
	items, err := s.Store.ClipsForVideo(r.Context(), caller(r).ID, id)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"items": items})
}

// getClip serves GET /v1/clips/{id}: one clip, for a shared /clip/<id> link (wave 3).
func (s *Server) getClip(w http.ResponseWriter, r *http.Request) {
	id, ok := clipParam(w, r)
	if !ok {
		return
	}
	items, err := s.Store.ClipCardsByIDs(r.Context(), caller(r).ID, []uuid.UUID{id})
	if err != nil {
		s.internal(w, r, err)
		return
	}
	if len(items) == 0 {
		writeErr(w, http.StatusNotFound, "not_found", "unknown clip")
		return
	}
	writeJSON(w, http.StatusOK, items[0])
}
