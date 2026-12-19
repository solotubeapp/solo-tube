package httpapi

import (
	"bytes"
	"crypto/rand"
	_ "embed"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"html/template"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"strings"

	"github.com/go-chi/chi/v5"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// ---------------------------------------------------------------- link landing pages (wave 3)
//
// /i/<code> (invite) and /s/<id> (share card) are the links people share. With the
// app installed, the OS opens them in the app (universal links / app links, see
// /.well-known below); everyone else gets this small page: the card's text, store
// buttons and a way into the web app. Server-rendered, no JavaScript framework, a
// few KB, with Open Graph tags so chat apps show a preview.

//go:embed landing.html
var landingHTML string

// templateExecutor is what renderLanding needs of a template.
type templateExecutor interface {
	Execute(w io.Writer, data any) error
}

// landingTmpl renders landing pages (a variable so a test can make rendering fail).
var landingTmpl templateExecutor = template.Must(template.New("landing").Parse(landingHTML))

// logoSVG is the app icon (never recoloured), inlined so the page needs no request for it.
const logoSVG = `<svg viewBox="0 0 100 100" xmlns="http://www.w3.org/2000/svg" aria-hidden="true"><defs><linearGradient id="bg" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#2A2A2A"/><stop offset="1" stop-color="#0E0E0E"/></linearGradient><linearGradient id="g" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#5CEB93"/><stop offset="1" stop-color="#11963F"/></linearGradient><radialGradient id="r" cx="0.5" cy="0.45" r="0.5"><stop offset="0" stop-color="#21CA59" stop-opacity="0.22"/><stop offset="1" stop-color="#21CA59" stop-opacity="0"/></radialGradient></defs><rect width="100" height="100" rx="22.5" fill="url(#bg)"/><rect width="100" height="100" rx="22.5" fill="url(#r)"/><rect x="0.6" y="0.6" width="98.8" height="98.8" rx="22" fill="none" stroke="#FFFFFF" stroke-opacity="0.10" stroke-width="1.2"/><circle cx="50" cy="50" r="27" fill="none" stroke="url(#g)" stroke-width="7.5"/><rect x="36" y="42.5" width="28" height="6.5" rx="3.25" fill="#FAFAFA"/><rect x="36" y="52.5" width="18" height="6.5" rx="3.25" fill="#F2D06B"/><path d="M30 33 A27 27 0 0 1 44 24" fill="none" stroke="#FFFFFF" stroke-opacity="0.55" stroke-width="2.2" stroke-linecap="round"/></svg>`

type landingPage struct {
	Title, Description, Image, URL, Base string
	Logo                                 template.HTML
	IOSAppStoreID, AppStoreURL           string
	PlayStoreURL                         string
	// Card body.
	Thumb, Eyebrow, Big, Heading, Native, Body, Note string
	// Invite pages only.
	InviteCode string
	Nonce      string
	WebURL     string
	WebLabel   string
}

// linkPreviewBots are crawlers that fetch a link to show its preview; their fetches
// are not counted as opens.
var linkPreviewBots = regexp.MustCompile(`(?i)bot|crawler|spider|facebookexternalhit|facebookcatalog|whatsapp|telegram|slack|discord|zalo|skype|embedly|preview|linkexpanding`)

func (s *Server) newLanding(r *http.Request, title, description, image string) landingPage {
	return landingPage{
		Title: title, Description: description, Image: image, URL: s.Cfg.ShareBaseURL + r.URL.Path, Base: s.Cfg.ShareBaseURL,
		Logo: template.HTML(logoSVG), IOSAppStoreID: s.Cfg.IOSAppStoreID, AppStoreURL: s.Cfg.AppStoreURL, PlayStoreURL: s.Cfg.PlayStoreURL,
	}
}

func (s *Server) renderLanding(w http.ResponseWriter, r *http.Request, status int, p landingPage) {
	nonce := make([]byte, 16)
	_, _ = rand.Read(nonce)
	p.Nonce = hex.EncodeToString(nonce)
	var buf bytes.Buffer
	if err := landingTmpl.Execute(&buf, p); err != nil {
		s.internal(w, r, err)
		return
	}
	h := w.Header()
	h.Set("Content-Type", "text/html; charset=utf-8")
	h.Set("Content-Security-Policy", "default-src 'none'; img-src https: data:; style-src 'unsafe-inline'; script-src 'nonce-"+p.Nonce+"'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'")
	h.Set("X-Content-Type-Options", "nosniff")
	h.Set("Referrer-Policy", "strict-origin-when-cross-origin")
	// Short private caching: a CDN must not serve the page, or opens go uncounted.
	h.Set("Cache-Control", "private, max-age=60")
	w.WriteHeader(status)
	_, _ = w.Write(buf.Bytes())
}

func (s *Server) notFoundLanding(w http.ResponseWriter, r *http.Request) {
	p := s.newLanding(r, "Link not found", "This Solo Tube link doesn't exist.", s.Cfg.ShareImageURL)
	p.Heading = "This link doesn't work"
	p.Body = "It may have been mistyped. You can still learn English with real YouTube videos on Solo Tube."
	p.WebURL, p.WebLabel = s.Cfg.ShareBaseURL+"/home", "Open Solo Tube on the web"
	s.renderLanding(w, r, http.StatusNotFound, p)
}

// storeURLWithReferrer adds the invite to the Google Play link (Play passes
// "referrer" to the installed app through the Install Referrer API).
func storeURLWithReferrer(play, code string) string {
	u, err := url.Parse(play)
	if err != nil || play == "" {
		return play
	}
	q := u.Query()
	q.Set("referrer", "utm_source=invite&utm_medium=referral&invite="+code)
	u.RawQuery = q.Encode()
	return u.String()
}

// inviteLanding serves GET /i/{code}.
func (s *Server) inviteLanding(w http.ResponseWriter, r *http.Request) {
	ri, err := s.Store.InviterByCode(r.Context(), chi.URLParam(r, "code"))
	if errors.Is(err, store.ErrNotFound) {
		s.notFoundLanding(w, r)
		return
	}
	if err != nil {
		s.internal(w, r, err)
		return
	}
	if !linkPreviewBots.MatchString(r.UserAgent()) {
		s.clicks().Invite(r.Context(), ri.Code)
	}
	who := firstName(ri.Name)
	heading := "You're invited to Solo Tube"
	if who != "" {
		heading = who + " invited you to Solo Tube"
	}
	p := s.newLanding(r, heading, fmt.Sprintf("Learn English with real YouTube videos. Join with this invite and you both get +%d free translations.", store.ReferralBonus), s.Cfg.ShareImageURL)
	p.Eyebrow = "Give 100, get 100"
	p.Heading = heading
	p.Body = fmt.Sprintf("Learn English with real YouTube videos and bilingual subtitles. Sign up with this invite and you both get +%d free translations.", store.ReferralBonus)
	p.InviteCode = ri.Code
	p.PlayStoreURL = storeURLWithReferrer(s.Cfg.PlayStoreURL, ri.Code)
	p.WebURL, p.WebLabel = s.Cfg.ShareBaseURL+"/invite?code="+url.QueryEscape(ri.Code), "Use Solo Tube on the web"
	s.renderLanding(w, r, http.StatusOK, p)
}

// shareLanding serves GET /s/{id}.
func (s *Server) shareLanding(w http.ResponseWriter, r *http.Request) {
	id := chi.URLParam(r, "id")
	if !reLinkID.MatchString(id) {
		s.notFoundLanding(w, r)
		return
	}
	l, err := s.resolveLink(r.Context(), id)
	if errors.Is(err, store.ErrNotFound) {
		s.notFoundLanding(w, r)
		return
	}
	if err != nil {
		s.internal(w, r, err)
		return
	}
	if !linkPreviewBots.MatchString(r.UserAgent()) {
		s.clicks().Link(r.Context(), l.ID)
	}
	var t linkTarget
	if err := json.Unmarshal(l.Target, &t); err != nil {
		s.internal(w, r, err)
		return
	}
	pv := l.Preview
	image := pv.Image
	if image == "" {
		image = s.Cfg.ShareImageURL
	}
	p := s.newLanding(r, pv.Title, pv.Description, image)
	p.WebURL, p.WebLabel = s.Cfg.ShareBaseURL+linkPath(l.Kind, t), "Watch on web"
	if image != s.Cfg.ShareImageURL {
		p.Thumb = image
	}
	switch l.Kind {
	case linkSentence:
		p.Eyebrow, p.Heading, p.Native = "A sentence to learn", "“"+pv.Quote+"”", pv.Native
		p.Note = pv.Source
	case linkWord:
		p.Eyebrow, p.Heading, p.Body = "A word to learn", pv.Title, pv.Description
		p.WebLabel = "Learn it on the web"
	case linkStreak:
		p.Eyebrow, p.Heading, p.Body = "Streak", pv.Title, pv.Description
		if t.Days > 0 {
			p.Big = fmt.Sprintf("🔥 %d", t.Days)
		}
		p.WebLabel = "Start learning on the web"
	case linkClip:
		p.Eyebrow, p.Heading, p.Body = "Clip", pv.Title, pv.Description
	default:
		p.Eyebrow, p.Heading, p.Body = "Video", pv.Title, pv.Description
	}
	s.renderLanding(w, r, http.StatusOK, p)
}

func firstName(name string) string {
	name = strings.TrimSpace(name)
	if f := strings.Fields(name); len(f) > 0 {
		return clip(f[0], 40)
	}
	return ""
}

// ---------------------------------------------------------------- universal links / app links

// appLinkPaths are the paths the apps open (everything a share or invite link uses,
// the long-link fallbacks of word and streak cards included: /search, /home). Same
// list as the Android intent filter and deploy/links/apple-app-site-association.
var appLinkPaths = []string{"/i/*", "/s/*", "/invite", "/watch/*", "/clip/*", "/clips", "/channel/*", "/streak", "/search", "/home"}

// appleAppSiteAssociation serves /.well-known/apple-app-site-association (404 until
// APPLE_TEAM_ID is set).
func (s *Server) appleAppSiteAssociation(w http.ResponseWriter, r *http.Request) {
	if s.Cfg.AppleTeamID == "" || s.Cfg.IOSBundleID == "" {
		http.NotFound(w, r)
		return
	}
	appID := s.Cfg.AppleTeamID + "." + s.Cfg.IOSBundleID
	comps := make([]map[string]string, 0, len(appLinkPaths))
	for _, p := range appLinkPaths {
		comps = append(comps, map[string]string{"/": p})
	}
	w.Header().Set("Cache-Control", "public, max-age=3600")
	writeJSON(w, http.StatusOK, map[string]any{
		"applinks": map[string]any{
			"apps":    []string{}, // iOS 12 and older
			"details": []map[string]any{{"appIDs": []string{appID}, "components": comps, "appID": appID, "paths": appLinkPaths}},
		},
	})
}

// assetLinks serves /.well-known/assetlinks.json (404 until ANDROID_CERT_SHA256 is set).
func (s *Server) assetLinks(w http.ResponseWriter, r *http.Request) {
	if s.Cfg.AndroidPackage == "" || len(s.Cfg.AndroidCertSHA256) == 0 {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Cache-Control", "public, max-age=3600")
	writeJSON(w, http.StatusOK, []map[string]any{{
		"relation": []string{"delegate_permission/common.handle_all_urls"},
		"target": map[string]any{
			"namespace": "android_app", "package_name": s.Cfg.AndroidPackage, "sha256_cert_fingerprints": s.Cfg.AndroidCertSHA256,
		},
	}})
}
