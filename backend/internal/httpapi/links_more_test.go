package httpapi

import (
	"context"
	"encoding/json"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// Edge cases of share links: clamped times, untitled clips, bad nested targets.
func TestShortLinkTargetEdges(t *testing.T) {
	e := setup(t)
	const tok = "dev:linkedge"

	// A negative moment opens the video from the start; a huge one is capped at a day.
	if status, l := e.link(tok, map[string]any{"kind": "video", "video_id": "vid00000001", "t": -5}); status != 200 || l.Path != "/watch/vid00000001" {
		t.Fatalf("negative t: %d %+v", status, l)
	}
	if status, l := e.link(tok, map[string]any{"kind": "video", "video_id": "vid00000002", "t": 999999}); status != 200 || l.Path != "/watch/vid00000002?t=86400" {
		t.Fatalf("huge t: %d %+v", status, l)
	}

	// A clip with no title of its own is shown under its video's title.
	ids, err := e.st.ReplaceClips(context.Background(), "vid00000003", []store.ClipDraft{{StartSec: 1.9, EndSec: 20, FirstCue: 1, LastCue: 1, Quality: 0.9}}, "test")
	must(t, err)
	if status, l := e.link(tok, map[string]any{"kind": "clip", "clip_id": ids[0].String()}); status != 200 || l.Preview.Title != "Video vid00000003" || l.Target["t"] != float64(1) {
		t.Fatalf("untitled clip: %d %+v", status, l)
	}

	if code := e.do("GET", "/v1/dictionary/zebra?lang=vi", tok, nil, nil); code != 200 {
		t.Fatalf("seed word: %d", code)
	}
	for _, c := range []struct {
		body   map[string]any
		status int
		code   string
	}{
		{map[string]any{"kind": "sentence", "video_id": "nope", "cue": 1}, 400, "bad_video_id"},
		{map[string]any{"kind": "sentence", "video_id": "vid00000001", "cue": -1}, 400, "bad_cue"},
		{map[string]any{"kind": "word", "word": "zebra", "video_id": "bad"}, 400, "bad_video_id"},
		{map[string]any{"kind": "word", "word": "zebra", "video_id": "zzzzzzzzzzz"}, 404, "not_found"},
		{map[string]any{"kind": "streak", "tz_offset": 9999}, 400, "bad_tz"},
	} {
		if status, out := e.link(tok, c.body); status != c.status || out.Error.Code != c.code {
			t.Errorf("%v: %d %q, want %d %q", c.body, status, out.Error.Code, c.status, c.code)
		}
	}
}

// Each store read a link needs answers 500 when it fails.
func TestShortLinkStoreFailures(t *testing.T) {
	e := setup(t)
	const tok = "dev:linkfail"
	if code := e.do("GET", "/v1/dictionary/zebra?lang=vi", tok, nil, nil); code != 200 {
		t.Fatalf("seed word: %d", code)
	}
	clipID := seedClip(t, e.st)
	for _, c := range []struct {
		name, table string
		body        map[string]any
	}{
		{"video", "videos", map[string]any{"kind": "video", "video_id": "vid00000001"}},
		{"sentence", "subtitle_tracks", map[string]any{"kind": "sentence", "video_id": "vid00000001", "cue": 1}},
		{"clip", "clips", map[string]any{"kind": "clip", "clip_id": clipID.String()}},
		{"lemma", "word_forms", map[string]any{"kind": "word", "word": "zebra"}},
		{"entry", "dictionary_entries", map[string]any{"kind": "word", "word": "zebra"}},
		{"streak", "activity_days", map[string]any{"kind": "streak", "tz_offset": 0}},
		{"create", "short_links", map[string]any{"kind": "video", "video_id": "vid00000001"}},
	} {
		t.Run(c.name, func(t *testing.T) {
			e.exec(`ALTER TABLE ` + c.table + ` RENAME TO ` + c.table + `_gone`)
			defer e.exec(`ALTER TABLE ` + c.table + `_gone RENAME TO ` + c.table)
			if status, out := e.link(tok, c.body); status != 500 || out.Error.Code != "internal" {
				t.Fatalf("%d %+v", status, out)
			}
		})
	}
}

// Resolving: unknown ids are cached as misses, and a link whose stored target is not
// a target object is an internal error, not a crash.
func TestResolveLinkCache(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	for range 2 { // the second answer comes from the cached miss
		if code := e.do("GET", "/v1/links/AAAAAAAB", "", nil, nil); code != 404 {
			t.Fatalf("unknown: %d", code)
		}
	}
	if v, err := e.rdb.Get(ctx, "sl:AAAAAAAB").Result(); err != nil || v != "" {
		t.Fatalf("miss not cached: %q %v", v, err)
	}

	bad, _ := json.Marshal(store.ShortLink{ID: "BADTARGET1", Kind: "video", Target: json.RawMessage(`[1,2]`)})
	must(t, e.rdb.Set(ctx, "sl:BADTARGET1", bad, time.Minute).Err())
	code, _, b := e.raw("GET", "/v1/links/BADTARGET1", "", "", nil)
	if code != 500 || errCode(b) != "internal" {
		t.Fatalf("bad target: %d %s", code, b)
	}

	// Garbage in the cache is ignored: the link is read from Postgres again.
	_, l := e.link("dev:linkcache", map[string]any{"kind": "video", "video_id": "vid00000001"})
	must(t, e.rdb.Set(ctx, "sl:"+l.ID, "{not json", time.Minute).Err())
	var got linkBody
	if code := e.do("GET", "/v1/links/"+l.ID, "", nil, &got); code != 200 || got.Path != "/watch/vid00000001" {
		t.Fatalf("garbage cache: %d %+v", code, got)
	}
}
