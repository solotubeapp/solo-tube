package httpapi

import (
	"context"
	"io"
	"net/http"
	"strings"
	"testing"

	"github.com/google/uuid"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

type linkBody struct {
	ID      string            `json:"id"`
	Kind    string            `json:"kind"`
	URL     string            `json:"url"`
	Path    string            `json:"path"`
	Target  map[string]any    `json:"target"`
	Preview store.LinkPreview `json:"preview"`
	Error   struct {
		Code string `json:"code"`
	} `json:"error"`
}

func (e *env) link(token string, body map[string]any) (int, linkBody) {
	e.t.Helper()
	var out linkBody
	status := e.do("POST", "/v1/links", token, body, &out)
	return status, out
}

// page fetches a landing page with a browser (or crawler) user agent.
func (e *env) page(path, ua string) (int, http.Header, string) {
	e.t.Helper()
	req, _ := http.NewRequest("GET", e.srv.URL+path, nil)
	req.Header.Set("User-Agent", ua)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		e.t.Fatal(err)
	}
	defer resp.Body.Close()
	raw, _ := io.ReadAll(resp.Body)
	return resp.StatusCode, resp.Header, string(raw)
}

const browserUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148"

func seedClip(t *testing.T, st *store.Store) uuid.UUID {
	ids, err := st.ReplaceClips(context.Background(), "vid00000002", []store.ClipDraft{{StartSec: 2.4, EndSec: 30, FirstCue: 1, LastCue: 2, Title: "A zebra says hello", Quality: 0.9}}, "test")
	must(t, err)
	return ids[0]
}

func TestShortLinks(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	e.api.Cfg.ShareBaseURL = "https://solo.test"
	e.api.Cfg.ShareImageURL = "https://solo.test/og/share.png"
	const alice = "dev:alice"

	// A sentence card: the server writes the text from the published subtitles.
	status, s1 := e.link(alice, map[string]any{"kind": "sentence", "video_id": "vid00000001", "cue": 2})
	if status != 200 || len(s1.ID) != store.ShortLinkIDLen || s1.URL != "https://solo.test/s/"+s1.ID || s1.Path != "/watch/vid00000001?t=2" ||
		s1.Preview.Quote != "Bye now." || s1.Preview.Native != "Tạm biệt." || !strings.Contains(s1.Preview.Source, "Video vid00000001") {
		t.Fatalf("sentence link: %d %+v", status, s1)
	}
	// The same card again is the same link; another learner gets their own.
	if _, again := e.link(alice, map[string]any{"kind": "sentence", "video_id": "vid00000001", "cue": 2}); again.ID != s1.ID {
		t.Fatalf("not deduplicated: %s vs %s", again.ID, s1.ID)
	}
	if _, bob := e.link("dev:bob", map[string]any{"kind": "sentence", "video_id": "vid00000001", "cue": 2}); bob.ID == s1.ID || bob.ID == "" {
		t.Fatalf("bob shares alice's link: %+v", bob)
	}
	// Guests can share too.
	if status, g := e.link("dev:anon-9", map[string]any{"kind": "video", "video_id": "vid00000003", "t": 95}); status != 200 || g.Path != "/watch/vid00000003?t=95" {
		t.Fatalf("guest video link: %d %+v", status, g)
	}

	// Bad and unknown targets.
	for _, c := range []struct {
		body   map[string]any
		status int
		code   string
	}{
		{map[string]any{"kind": "sentence", "video_id": "vid00000001", "cue": 99}, 404, "not_found"},
		{map[string]any{"kind": "sentence", "video_id": "vid00000001"}, 400, "bad_cue"},
		{map[string]any{"kind": "video", "video_id": "nope"}, 400, "bad_video_id"},
		{map[string]any{"kind": "video", "video_id": "zzzzzzzzzzz"}, 404, "not_found"},
		{map[string]any{"kind": "clip", "clip_id": "x"}, 400, "bad_clip_id"},
		{map[string]any{"kind": "clip", "clip_id": uuid.NewString()}, 404, "not_found"},
		{map[string]any{"kind": "word", "word": "notaword"}, 404, "not_found"},
		{map[string]any{"kind": "word", "word": ""}, 400, "bad_word"},
		{map[string]any{"kind": "page", "video_id": "vid00000001"}, 400, "bad_kind"},
		{map[string]any{"kind": "video", "video_id": "vid00000001", "lang": "fr"}, 400, "bad_lang"},
		{map[string]any{"kind": "video", "video_id": "vid00000001", "title": "made up"}, 400, "bad_request"},
	} {
		if status, out := e.link(alice, c.body); status != c.status || out.Error.Code != c.code {
			t.Errorf("%v: %d %q, want %d %q", c.body, status, out.Error.Code, c.status, c.code)
		}
	}

	// A word card (the dictionary entry must exist): in its video when one is given.
	if code := e.do("GET", "/v1/dictionary/zebra?lang=vi", alice, nil, nil); code != 200 {
		t.Fatalf("seed word: %d", code)
	}
	if status, w := e.link(alice, map[string]any{"kind": "word", "word": "Zebra"}); status != 200 || w.Path != "/search?q=zebra" ||
		w.Preview.Title != "zebra — ngựa vằn" || w.Preview.Image != "https://solo.test/og/share.png" {
		t.Fatalf("word link: %d %+v", status, w)
	}
	if status, w := e.link(alice, map[string]any{"kind": "word", "word": "zebra", "video_id": "vid00000001", "t": 1}); status != 200 || w.Path != "/watch/vid00000001?t=1" {
		t.Fatalf("word link in video: %d %+v", status, w)
	}

	// A clip opens in the Clips feed.
	clipID := seedClip(t, e.st)
	if status, c := e.link(alice, map[string]any{"kind": "clip", "clip_id": clipID.String()}); status != 200 || c.Path != "/clip/"+clipID.String() ||
		c.Preview.Title != "A zebra says hello" {
		t.Fatalf("clip link: %d %+v", status, c)
	}

	// A streak card counts the creator's own days (no claim from the client).
	_, err := e.st.Pool.Exec(ctx, `INSERT INTO activity_days (user_id, day, watch_sec) SELECT id, (now() AT TIME ZONE 'UTC')::date - d, 600
		FROM users, generate_series(0, 2) d WHERE firebase_uid = 'dev:alice'`)
	must(t, err)
	status, sk := e.link(alice, map[string]any{"kind": "streak", "tz_offset": 0, "days": 999})
	if status != 400 { // unknown fields are refused
		t.Fatalf("streak with days: %d", status)
	}
	if status, sk = e.link(alice, map[string]any{"kind": "streak", "tz_offset": 0}); status != 200 || sk.Path != "/home" || sk.Target["days"] != float64(3) ||
		sk.Preview.Title != "A 3-day streak on Solo Tube" {
		t.Fatalf("streak link: %d %+v", status, sk)
	}

	// Resolving needs no account and counts an open.
	var got linkBody
	if code := e.do("GET", "/v1/links/"+s1.ID, "", nil, &got); code != 200 || got.Path != s1.Path || got.Kind != "sentence" {
		t.Fatalf("resolve: %d %+v", code, got)
	}
	for _, id := range []string{"nope!", "AAAAAAAA"} {
		if code := e.do("GET", "/v1/links/"+id, "", nil, nil); code != 404 {
			t.Fatalf("resolve %s: %d", id, code)
		}
	}
}

func TestShortLinkCreationRateLimit(t *testing.T) {
	e := setup(t)
	for i := range 30 {
		if status, _ := e.link("dev:spam", map[string]any{"kind": "video", "video_id": "vid00000001", "t": i}); status != 200 {
			t.Fatalf("link %d: %d", i, status)
		}
	}
	if status, _ := e.link("dev:spam", map[string]any{"kind": "video", "video_id": "vid00000001", "t": 31}); status != 429 {
		t.Fatalf("31st link in a minute: %d", status)
	}
}

func TestLandingPages(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	e.api.Cfg.ShareBaseURL = "https://solo.test"
	e.api.Cfg.ShareImageURL = "https://solo.test/og/share.png"
	e.api.Cfg.PlayStoreURL = "https://play.google.com/store/apps/details?id=com.solotube.solo_tube"

	// Text from the catalog is escaped.
	_, err := e.st.Pool.Exec(ctx, `UPDATE videos SET title = '<script>alert(1)</script> & more', thumbnail_url = 'https://i.ytimg.com/vi/vid00000001/hq.jpg' WHERE id = 'vid00000001'`)
	must(t, err)
	_, l := e.link("dev:alice", map[string]any{"kind": "sentence", "video_id": "vid00000001", "cue": 1})
	status, h, body := e.page("/s/"+l.ID, browserUA)
	if status != 200 || !strings.HasPrefix(h.Get("Content-Type"), "text/html") || !strings.Contains(h.Get("Content-Security-Policy"), "default-src 'none'") {
		t.Fatalf("landing: %d %v", status, h)
	}
	for _, want := range []string{
		`<meta property="og:title" content="“Hello zebra.”">`,
		`<meta property="og:image" content="https://i.ytimg.com/vi/vid00000001/hq.jpg">`,
		`<meta property="og:url" content="https://solo.test/s/` + l.ID + `">`,
		`Chào ngựa vằn.`,
		`href="https://solo.test/watch/vid00000001"`, // the first line starts at 0 s
		`Watch on web`,
		`Get it on Google Play`,
		`&lt;script&gt;alert(1)&lt;/script&gt; &amp; more`,
	} {
		if !strings.Contains(body, want) {
			t.Errorf("landing page lacks %s", want)
		}
	}
	if strings.Contains(body, "<script>alert") || strings.Contains(body, "App Store") {
		t.Errorf("unescaped title or App Store button without a URL:\n%s", body)
	}
	if status, _, body := e.page("/s/AAAAAAAA", browserUA); status != 404 || !strings.Contains(body, "This link doesn&#39;t work") {
		t.Fatalf("unknown link: %d", status)
	}

	// Invite page: the inviter's first name, the code, the deferred-invite script.
	e.user("dev:alice", "Alice Nguyen")
	var ref referralBody
	e.do("GET", "/v1/referral", "dev:alice", nil, &ref)
	status, h, body = e.page("/i/"+strings.ToLower(ref.Code), browserUA)
	if status != 200 {
		t.Fatalf("invite page: %d", status)
	}
	nonce := h.Get("Content-Security-Policy")
	for _, want := range []string{
		"Alice invited you to Solo Tube", `<span id="code">` + ref.Code + `</span>`, "flutter.pending_invite",
		"referrer=utm_source%3Dinvite%26utm_medium%3Dreferral%26invite%3D" + ref.Code, `href="https://solo.test/invite?code=` + ref.Code + `"`,
	} {
		if !strings.Contains(body, want) {
			t.Errorf("invite page lacks %s", want)
		}
	}
	if i := strings.Index(nonce, "'nonce-"); i < 0 || !strings.Contains(body, `nonce="`+strings.TrimSuffix(strings.Split(nonce[i+7:], "'")[0], "'")+`"`) {
		t.Errorf("script nonce does not match CSP %q", nonce)
	}
	if status, _, _ := e.page("/i/NOPE234", browserUA); status != 404 {
		t.Fatalf("unknown invite: %d", status)
	}

	// Opens are counted in Redis and flushed to Postgres in one batch; link-preview
	// crawlers are not counted.
	e.page("/s/"+l.ID, browserUA)
	e.page("/s/"+l.ID, "facebookexternalhit/1.1")
	e.page("/s/"+l.ID, "WhatsApp/2.23")
	e.do("GET", "/v1/links/"+l.ID, "", nil, nil)
	must(t, e.api.clicks().Flush(ctx))
	var clicks, inviteClicks int64
	must(t, e.st.Pool.QueryRow(ctx, `SELECT clicks FROM short_links WHERE id = $1`, l.ID).Scan(&clicks))
	must(t, e.st.Pool.QueryRow(ctx, `SELECT clicks FROM referral_codes WHERE code = $1`, ref.Code).Scan(&inviteClicks))
	if clicks != 3 || inviteClicks != 1 {
		t.Fatalf("clicks: link %d invite %d", clicks, inviteClicks)
	}
	// An empty flush is a no-op; later clicks add up.
	must(t, e.api.clicks().Flush(ctx))
	e.page("/s/"+l.ID, browserUA)
	must(t, e.api.clicks().Flush(ctx))
	must(t, e.st.Pool.QueryRow(ctx, `SELECT clicks FROM short_links WHERE id = $1`, l.ID).Scan(&clicks))
	if clicks != 4 {
		t.Fatalf("clicks after second flush: %d", clicks)
	}
}

func TestWellKnownAppLinks(t *testing.T) {
	e := setup(t)
	if code := e.do("GET", "/.well-known/apple-app-site-association", "", nil, nil); code != 404 {
		t.Fatalf("AASA without team id: %d", code)
	}
	if code := e.do("GET", "/.well-known/assetlinks.json", "", nil, nil); code != 404 {
		t.Fatalf("assetlinks without fingerprint: %d", code)
	}
	e.api.Cfg.AppleTeamID, e.api.Cfg.IOSBundleID = "ABCDE12345", "com.solotube.soloTube"
	e.api.Cfg.AndroidPackage, e.api.Cfg.AndroidCertSHA256 = "com.solotube.solo_tube", []string{"AA:BB"}
	var aasa struct {
		Applinks struct {
			Details []struct {
				AppIDs     []string            `json:"appIDs"`
				Components []map[string]string `json:"components"`
			} `json:"details"`
		} `json:"applinks"`
	}
	if code := e.do("GET", "/.well-known/apple-app-site-association", "", nil, &aasa); code != 200 || len(aasa.Applinks.Details) != 1 ||
		aasa.Applinks.Details[0].AppIDs[0] != "ABCDE12345.com.solotube.soloTube" || aasa.Applinks.Details[0].Components[0]["/"] != "/i/*" {
		t.Fatalf("AASA: %d %+v", code, aasa)
	}
	// The long-link fallbacks of word and streak cards open the app too (QA round 5 L5).
	paths := map[string]bool{}
	for _, c := range aasa.Applinks.Details[0].Components {
		paths[c["/"]] = true
	}
	for _, p := range []string{"/search", "/home", "/streak", "/watch/*", "/clip/*"} {
		if !paths[p] {
			t.Errorf("AASA: %s missing from %v", p, paths)
		}
	}
	var al []struct {
		Target struct {
			Package string   `json:"package_name"`
			Certs   []string `json:"sha256_cert_fingerprints"`
		} `json:"target"`
	}
	if code := e.do("GET", "/.well-known/assetlinks.json", "", nil, &al); code != 200 || len(al) != 1 || al[0].Target.Package != "com.solotube.solo_tube" || al[0].Target.Certs[0] != "AA:BB" {
		t.Fatalf("assetlinks: %d %+v", code, al)
	}
}

func TestGetClip(t *testing.T) {
	e := setup(t)
	id := seedClip(t, e.st)
	var c struct {
		ID      string `json:"id"`
		VideoID string `json:"video_id"`
		Title   string `json:"title"`
		Video   struct {
			Title string `json:"title"`
		} `json:"video"`
	}
	if code := e.do("GET", "/v1/clips/"+id.String(), "dev:alice", nil, &c); code != 200 || c.ID != id.String() || c.VideoID != "vid00000002" || c.Video.Title == "" {
		t.Fatalf("clip: %d %+v", code, c)
	}
	if code := e.do("GET", "/v1/clips/"+uuid.NewString(), "dev:alice", nil, nil); code != 404 {
		t.Fatalf("unknown clip: %d", code)
	}
	if code := e.do("GET", "/v1/clips/nope", "dev:alice", nil, nil); code != 400 {
		t.Fatalf("bad clip id: %d", code)
	}
}
