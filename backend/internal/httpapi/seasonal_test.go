package httpapi

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/seasonal"
)

type themeBody struct {
	Pack *struct {
		ID       string    `json:"id"`
		StartsAt time.Time `json:"starts_at"`
		EndsAt   time.Time `json:"ends_at"`
		Effect   string    `json:"effect"`
		Effects  bool      `json:"effects"`
		Forced   bool      `json:"forced"`
		Dark     struct {
			Accent string `json:"accent"`
		} `json:"dark"`
		Light struct {
			Accent string `json:"accent"`
		} `json:"light"`
		Playlist struct {
			Title string `json:"title"`
			Count int    `json:"count"`
		} `json:"playlist"`
	} `json:"pack"`
	RefreshSec int `json:"refresh_sec"`
}

func (e *env) theme(t *testing.T) themeBody {
	t.Helper()
	e.api.theme.reset()
	var b themeBody
	if code := e.do("GET", "/v1/config/theme", "", nil, &b); code != 200 {
		t.Fatalf("theme: %d", code)
	}
	return b
}

func TestThemeConfigByDate(t *testing.T) {
	e := setup(t)
	e.api.Cfg.SeasonalThemes = true
	b := e.theme(t)
	want, ok := seasonal.ActiveAt(time.Now())
	switch {
	case !ok && b.Pack != nil:
		t.Fatalf("no window today, got %+v", b.Pack)
	case ok && (b.Pack == nil || b.Pack.ID != want.Pack || !b.Pack.StartsAt.Equal(want.Start) || !b.Pack.EndsAt.Equal(want.End)):
		t.Fatalf("today's pack: want %+v, got %+v", want, b.Pack)
	case ok && (b.Pack.Forced || !b.Pack.Effects || b.Pack.Dark.Accent == "" || b.Pack.Light.Accent == "" || b.Pack.Playlist.Title == ""):
		t.Fatalf("pack fields: %+v", b.Pack)
	}
	if b.RefreshSec <= 0 {
		t.Fatalf("refresh_sec: %d", b.RefreshSec)
	}
}

func TestThemeConfigOverrideAndKillSwitch(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	e.api.Cfg.SeasonalThemes = true

	until := time.Now().Add(72 * time.Hour).Truncate(time.Second)
	must(t, e.st.ForceSeasonalPack(ctx, seasonal.Tet, &until))
	b := e.theme(t)
	if b.Pack == nil || b.Pack.ID != seasonal.Tet || !b.Pack.Forced || !b.Pack.EndsAt.Equal(until) || b.Pack.Effect != "blossoms" {
		t.Fatalf("forced pack: %+v", b.Pack)
	}

	// An expired override falls back to the date windows.
	past := time.Now().Add(-time.Minute)
	must(t, e.st.ForceSeasonalPack(ctx, seasonal.Halloween, &past))
	if b := e.theme(t); b.Pack != nil && b.Pack.Forced {
		t.Fatalf("expired override still applied: %+v", b.Pack)
	}

	// Open-ended override: a rolling window in whole hours.
	must(t, e.st.ForceSeasonalPack(ctx, seasonal.TrungThu, nil))
	b = e.theme(t)
	if b.Pack == nil || b.Pack.ID != seasonal.TrungThu || b.Pack.EndsAt.Minute() != 0 || b.Pack.EndsAt.Before(time.Now().Add(47*time.Hour)) {
		t.Fatalf("open override: %+v", b.Pack)
	}

	// Effects switch keeps the pack, without animations.
	must(t, e.st.SetSeasonalEffects(ctx, false))
	if b := e.theme(t); b.Pack == nil || b.Pack.Effects {
		t.Fatalf("effects off: %+v", b.Pack)
	}

	// Remote kill switch.
	must(t, e.st.SetSeasonalEnabled(ctx, false))
	if b := e.theme(t); b.Pack != nil {
		t.Fatalf("kill switch: %+v", b.Pack)
	}
	must(t, e.st.SetSeasonalEnabled(ctx, true))
	if b := e.theme(t); b.Pack == nil {
		t.Fatal("back on: no pack")
	}
	// Environment kill switch wins over everything.
	e.api.Cfg.SeasonalThemes = false
	if b := e.theme(t); b.Pack != nil {
		t.Fatalf("env kill switch: %+v", b.Pack)
	}

	// Back to the dates.
	e.api.Cfg.SeasonalThemes = true
	must(t, e.st.ForceSeasonalPack(ctx, "", nil))
	if b := e.theme(t); b.Pack != nil && b.Pack.Forced {
		t.Fatalf("auto: %+v", b.Pack)
	}
}

func TestThemeConfigCaching(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	e.api.Cfg.SeasonalThemes = true
	e.api.Cfg.ThemeMaxAge = 5 * time.Minute
	must(t, e.st.ForceSeasonalPack(ctx, seasonal.Noel, nil))
	e.api.theme.reset()

	get := func(etag string) (*http.Response, string) {
		req, _ := http.NewRequest("GET", e.srv.URL+"/v1/config/theme", nil)
		if etag != "" {
			req.Header.Set("If-None-Match", etag)
		}
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		b, _ := io.ReadAll(resp.Body)
		return resp, string(b)
	}
	resp, body := get("")
	etag := resp.Header.Get("ETag")
	cc := resp.Header.Get("Cache-Control")
	if resp.StatusCode != 200 || etag == "" || !strings.Contains(body, `"id":"noel"`) {
		t.Fatalf("first: %d %q %s", resp.StatusCode, etag, body)
	}
	if !strings.Contains(cc, "public") || !strings.Contains(cc, "max-age=300") || !strings.Contains(cc, "stale-if-error") {
		t.Fatalf("Cache-Control: %q", cc)
	}
	if resp, _ := get(etag); resp.StatusCode != http.StatusNotModified {
		t.Fatalf("revalidation: %d", resp.StatusCode)
	}
	// No user data: the same answer with or without a token, so CDNs may share it.
	var withToken themeBody
	e.do("GET", "/v1/config/theme", "dev:alice", nil, &withToken)
	if withToken.Pack == nil || withToken.Pack.ID != "noel" {
		t.Fatalf("with token: %+v", withToken.Pack)
	}

	// One instance reuses its rendered body for a few seconds: a switch shows after that.
	must(t, e.st.SetSeasonalEnabled(ctx, false))
	if _, body := get(""); !strings.Contains(body, `"id":"noel"`) {
		t.Fatalf("render cache bypassed: %s", body)
	}
	e.api.theme.reset()
	resp, body = get(etag)
	if resp.StatusCode != 200 || !strings.Contains(body, `"pack":null`) || resp.Header.Get("ETag") == etag {
		t.Fatalf("after switch: %d %s", resp.StatusCode, body)
	}
}

func TestThemePlaylist(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	e.api.Cfg.SeasonalThemes = true
	// vid00000003 is tagged for Tết; vid00000001 is curated.
	_, err := e.st.Pool.Exec(ctx, `
		INSERT INTO tags (slug, name) VALUES ('lunar-new-year', 'Lunar New Year');
		INSERT INTO video_tags (video_id, tag_id, weight) SELECT 'vid00000003', id, 0.9 FROM tags WHERE slug = 'lunar-new-year';`)
	must(t, err)
	must(t, e.st.AddSeasonalPlaylistVideos(ctx, seasonal.Tet, []string{"vid00000001"}))
	if err := e.st.AddSeasonalPlaylistVideos(ctx, seasonal.Tet, []string{"nope0000000"}); err == nil {
		t.Fatal("unknown video added")
	}

	var pl struct {
		Pack  string `json:"pack"`
		Title string `json:"title"`
		Items []struct {
			ID string `json:"id"`
		} `json:"items"`
	}
	if code := e.do("GET", "/v1/config/theme/tet/playlist", "", nil, &pl); code != 200 {
		t.Fatalf("playlist: %d", code)
	}
	if pl.Title != "Tết playlist" || len(pl.Items) != 2 || pl.Items[0].ID != "vid00000001" || pl.Items[1].ID != "vid00000003" {
		t.Fatalf("playlist: %+v", pl)
	}
	if code := e.do("GET", "/v1/config/theme/easter/playlist", "", nil, nil); code != 404 {
		t.Fatalf("unknown pack: %d", code)
	}

	// The count on the config matches; edits show once the cache key is dropped.
	must(t, e.st.ForceSeasonalPack(ctx, seasonal.Tet, nil))
	if b := e.theme(t); b.Pack == nil || b.Pack.Playlist.Count != 2 {
		t.Fatalf("count: %+v", b.Pack)
	}
	must(t, e.st.AddSeasonalPlaylistVideos(ctx, seasonal.Tet, []string{"vid00000002"}))
	if b := e.theme(t); b.Pack.Playlist.Count != 2 {
		t.Fatalf("cached count changed early: %d", b.Pack.Playlist.Count)
	}
	e.rdb.Del(ctx, ThemePlaylistKey(seasonal.Tet))
	if b := e.theme(t); b.Pack.Playlist.Count != 3 {
		t.Fatalf("count after edit: %d", b.Pack.Playlist.Count)
	}
	must(t, e.st.RemoveSeasonalPlaylistVideos(ctx, seasonal.Tet, []string{"vid00000001"}))
	ids, err := e.st.SeasonalPlaylistIDs(ctx, seasonal.Tet)
	if err != nil || len(ids) != 1 || ids[0] != "vid00000002" {
		t.Fatalf("after remove: %v %v", ids, err)
	}
}

// Review #21: while a pack shows, apps ask again often enough that the kill switch
// reaches them within the hour, and caches never keep a pack for a day.
func TestThemeKillSwitchReachesApps(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	e.api.Cfg.SeasonalThemes = true
	e.api.Cfg.ThemeMaxAge = 5 * time.Minute
	must(t, e.st.ForceSeasonalPack(ctx, seasonal.Noel, nil))
	e.api.theme.reset()
	req, _ := http.NewRequest("GET", e.srv.URL+"/v1/config/theme", nil)
	resp, err := http.DefaultClient.Do(req)
	must(t, err)
	var b themeBody
	must(t, json.NewDecoder(resp.Body).Decode(&b))
	resp.Body.Close()
	if b.Pack == nil || b.RefreshSec <= 0 || b.RefreshSec > 1800 {
		t.Fatalf("active pack refresh: %d %+v", b.RefreshSec, b.Pack)
	}
	if cc := resp.Header.Get("Cache-Control"); strings.Contains(cc, "stale-if-error=86400") {
		t.Fatalf("a killed pack could stay in caches for a day: %q", cc)
	}
	// Nothing to show: apps may wait longer.
	must(t, e.st.SetSeasonalEnabled(ctx, false))
	if b := e.theme(t); b.Pack != nil || b.RefreshSec < 3600 {
		t.Fatalf("no pack refresh: %d", b.RefreshSec)
	}
}
