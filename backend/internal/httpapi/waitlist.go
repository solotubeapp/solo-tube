package httpapi

import (
	"net/http"

	"github.com/solotubeapp/solo-tube/backend/internal/auth"
)

// launchNotify handles POST /v1/public/launch-notify: the landing site's "Notify me at
// launch" form. Public (no account needed), rate limited per IP, idempotent. The
// answer never says whether an address was already on the list.
func (s *Server) launchNotify(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Email  string `json:"email"`
		Locale string `json:"locale"`
		Source string `json:"source"`
	}
	if !decode(w, r, 1<<10, &b) {
		return
	}
	email, err := auth.NormalizeEmail(b.Email)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "bad_email", "invalid email address")
		return
	}
	locale := b.Locale
	if locale != "vi" {
		locale = "en"
	}
	source := b.Source
	switch source {
	case "hero", "pricing", "download", "premium":
	default:
		source = "other"
	}
	if err := s.Store.JoinLaunchWaitlist(r.Context(), email, locale, source); err != nil {
		s.internal(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}
