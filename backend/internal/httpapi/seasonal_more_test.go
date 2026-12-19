package httpapi

import (
	"context"
	"fmt"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/seasonal"
)

// Between seasons there is no pack (today may be inside a window, so the date is chosen).
func TestThemeBetweenSeasons(t *testing.T) {
	e := setup(t)
	e.api.Cfg.SeasonalThemes = true
	day := time.Date(2027, 1, 1, 12, 0, 0, 0, time.UTC)
	for _, ok := seasonal.ActiveAt(day); ok; _, ok = seasonal.ActiveAt(day) {
		day = day.AddDate(0, 0, 1)
	}
	if p, err := e.api.activeTheme(context.Background(), day); err != nil || p != nil {
		t.Fatalf("%s: %+v %v", day, p, err)
	}
}

// A pack is never served from the response cache past its end.
func TestThemeCacheEndsWithPack(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	e.api.Cfg.SeasonalThemes = true
	e.api.theme.reset()
	until := time.Now().Add(1500 * time.Millisecond)
	must(t, e.st.ForceSeasonalPack(ctx, seasonal.Halloween, &until))
	var b themeBody
	if code := e.do("GET", "/v1/config/theme", "", nil, &b); code != 200 || b.Pack == nil || b.Pack.ID != seasonal.Halloween {
		t.Fatalf("forced: %d %+v", code, b.Pack)
	}
	time.Sleep(time.Until(until) + 100*time.Millisecond)
	b = themeBody{}
	if code := e.do("GET", "/v1/config/theme", "", nil, &b); code != 200 || (b.Pack != nil && b.Pack.ID == seasonal.Halloween) {
		t.Fatalf("after its end: %d %+v", code, b.Pack)
	}
}

// A long curated list is cut to the playlist size.
func TestThemePlaylistCap(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	e.cloneVideos("tet", themePlaylistMax+5)
	ids := make([]string, themePlaylistMax+5)
	for i := range ids {
		ids[i] = fmt.Sprintf("tet%08d", i+1)
	}
	must(t, e.st.AddSeasonalPlaylistVideos(ctx, seasonal.Tet, ids))
	var pl struct {
		Items []struct {
			ID string `json:"id"`
		} `json:"items"`
	}
	if code := e.do("GET", "/v1/config/theme/tet/playlist", "", nil, &pl); code != 200 || len(pl.Items) != themePlaylistMax || pl.Items[0].ID != ids[0] {
		t.Fatalf("playlist: %d %d", code, len(pl.Items))
	}
}

func TestThemeStoreFailures(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	e.api.Cfg.SeasonalThemes = true
	e.exec(`INSERT INTO tags (slug, name) VALUES ('lunar-new-year', 'Lunar New Year');
		INSERT INTO video_tags (video_id, tag_id, weight) SELECT 'vid00000003', id, 0.9 FROM tags WHERE slug = 'lunar-new-year'`)
	must(t, e.st.AddSeasonalPlaylistVideos(ctx, seasonal.Tet, []string{"vid00000001"}))
	must(t, e.st.ForceSeasonalPack(ctx, seasonal.Tet, nil))
	get := func() int {
		e.api.theme.reset()
		e.rdb.FlushDB(ctx)
		code, _, _ := e.raw("GET", "/v1/config/theme", "", "", nil)
		return code
	}
	if code := get(); code != 200 {
		t.Fatalf("healthy: %d", code)
	}
	for _, c := range []struct {
		name, table, like string
		skip              int
	}{
		{"config", "seasonal_config", "", 0},
		{"curated ids", "seasonal_playlist_items", "", 0},
		{"curated cards", "videos", "%unnest($2::text[]) WITH ORDINALITY%", 0},
		{"tagged ids", "video_tags", "", 0},
		{"tagged cards", "videos", "%unnest($2::text[]) WITH ORDINALITY%", 1},
	} {
		t.Run(c.name, func(t *testing.T) {
			if c.like != "" {
				defer e.failQueryAfter(c.table, c.like, c.skip)()
			} else {
				e.exec(`ALTER TABLE ` + c.table + ` RENAME TO ` + c.table + `_gone`)
				defer e.exec(`ALTER TABLE ` + c.table + `_gone RENAME TO ` + c.table)
			}
			if code := get(); code != 500 {
				t.Fatalf("%d", code)
			}
		})
	}
}
