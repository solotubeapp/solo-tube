package httpapi

import (
	"context"
	"encoding/json"
	"strings"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// Each kind of share card has its own landing page wording.
func TestLandingPageKinds(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	e.api.Cfg.ShareBaseURL = "https://solo.test"
	e.api.Cfg.ShareImageURL = "https://solo.test/og/share.png"
	const tok = "dev:landkinds"

	if code := e.do("GET", "/v1/dictionary/zebra?lang=vi", tok, nil, nil); code != 200 {
		t.Fatalf("seed word: %d", code)
	}
	clipID := seedClip(t, e.st)
	user := e.userID(tok)
	e.exec(`INSERT INTO activity_days (user_id, day, watch_sec) VALUES ($1, (now() AT TIME ZONE 'UTC')::date, 600)`, user)

	for _, c := range []struct {
		body map[string]any
		want []string
	}{
		{map[string]any{"kind": "word", "word": "zebra"}, []string{"A word to learn", "Learn it on the web", `content="https://solo.test/og/share.png"`, `href="https://solo.test/search?q=zebra"`}},
		{map[string]any{"kind": "streak", "tz_offset": 0}, []string{"Streak", "🔥 1", "Start learning on the web", `href="https://solo.test/home"`}},
		{map[string]any{"kind": "clip", "clip_id": clipID.String()}, []string{"Clip", "A zebra says hello", `href="https://solo.test/clip/` + clipID.String() + `"`}},
		{map[string]any{"kind": "video", "video_id": "vid00000002", "t": 3}, []string{"Video", "Watch on web", `href="https://solo.test/watch/vid00000002?t=3"`}},
	} {
		status, l := e.link(tok, c.body)
		if status != 200 {
			t.Fatalf("%v: %d", c.body, status)
		}
		code, _, body := e.page("/s/"+l.ID, browserUA)
		if code != 200 {
			t.Fatalf("%s page: %d", l.Kind, code)
		}
		for _, w := range c.want {
			if !strings.Contains(body, w) {
				t.Errorf("%s page lacks %s", l.Kind, w)
			}
		}
	}

	// A new learner's streak card shows no fire count.
	_, l := e.link("dev:landnew", map[string]any{"kind": "streak", "tz_offset": 0})
	if code, _, body := e.page("/s/"+l.ID, browserUA); code != 200 || strings.Contains(body, "🔥") || !strings.Contains(body, "Learning English on Solo Tube") {
		t.Fatalf("zero streak: %d", code)
	}

	// Malformed ids are not looked up; a stored target that is not an object is an error.
	if code, _, _ := e.page("/s/ab", browserUA); code != 404 {
		t.Fatalf("short id: %d", code)
	}
	bad, _ := json.Marshal(store.ShortLink{ID: "BADTARGET2", Kind: "video", Target: json.RawMessage(`"x"`)})
	must(t, e.rdb.Set(ctx, "sl:BADTARGET2", bad, time.Minute).Err())
	if code, _, _ := e.page("/s/BADTARGET2", browserUA); code != 500 {
		t.Fatalf("bad target: %d", code)
	}
	e.exec(`ALTER TABLE short_links RENAME TO short_links_gone`)
	if code, _, _ := e.page("/s/AAAAAAAC", browserUA); code != 500 {
		t.Fatalf("store down: %d", code)
	}
}

func TestInviteLandingEdges(t *testing.T) {
	e := setup(t)
	e.api.Cfg.ShareBaseURL = "https://solo.test"
	// An inviter without a name: the general heading.
	var ref referralBody
	e.do("GET", "/v1/referral", "dev:noname", nil, &ref)
	if code, _, body := e.page("/i/"+ref.Code, browserUA); code != 200 || !strings.Contains(body, "You&#39;re invited to Solo Tube") {
		t.Fatalf("nameless invite: %d", code)
	}
	e.exec(`ALTER TABLE referral_codes RENAME TO referral_codes_gone`)
	if code, _, _ := e.page("/i/"+ref.Code, browserUA); code != 500 {
		t.Fatalf("store down: %d", code)
	}
}

func TestStoreURLWithReferrer(t *testing.T) {
	for _, c := range []struct{ in, want string }{
		{"", ""},
		{"://bad", "://bad"},
		{"https://play.google.com/store/apps/details?id=x", "https://play.google.com/store/apps/details?id=x&referrer=utm_source%3Dinvite%26utm_medium%3Dreferral%26invite%3DABC"},
	} {
		if got := storeURLWithReferrer(c.in, "ABC"); got != c.want {
			t.Errorf("%q: %q", c.in, got)
		}
	}
	if firstName("   ") != "" || firstName(" Lan  Pham ") != "Lan" {
		t.Error("firstName")
	}
}
