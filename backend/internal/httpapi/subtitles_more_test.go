package httpapi

import (
	"context"
	"encoding/json"
	"testing"
	"time"
)

func TestSubtitleRequests(t *testing.T) {
	e := setup(t)
	const tok = "dev:subsreq"
	get := func(path string, headers map[string]string) (int, []byte, string) {
		code, h, b := e.raw("GET", path, tok, "", headers)
		return code, b, h.Get("ETag")
	}
	if code, b, _ := get("/v1/videos/bad/subtitles", nil); code != 400 || errCode(b) != "bad_video_id" {
		t.Fatalf("bad id: %d %s", code, b)
	}
	if code, b, _ := get("/v1/videos/vid00000001/subtitles?lang=xx", nil); code != 400 || errCode(b) != "bad_lang" {
		t.Fatalf("bad lang: %d %s", code, b)
	}
	// Without a language the native default (Vietnamese) is paired with English.
	code, b, etag := get("/v1/videos/vid00000001/subtitles", nil)
	var doc subtitleDoc
	if code != 200 || json.Unmarshal(b, &doc) != nil || doc.Lang != "vi" || len(doc.Cues) == 0 || doc.Cues[0].TR != "Chào ngựa vằn." {
		t.Fatalf("default lang: %d %s", code, b)
	}
	// English alone has no translation column.
	var en subtitleDoc
	if code, b, _ := get("/v1/videos/vid00000001/subtitles?lang=en", nil); code != 200 || json.Unmarshal(b, &en) != nil || en.Cues[0].TR != "" {
		t.Fatalf("en: %d %s", code, b)
	}
	// The app revalidates with the ETag.
	if code, _, _ := get("/v1/videos/vid00000001/subtitles", map[string]string{"If-None-Match": etag}); code != 304 {
		t.Fatalf("revalidate: %d", code)
	}
}

func TestSubtitlePerMinuteLimit(t *testing.T) {
	e := setup(t)
	const tok = "dev:subsrate"
	for i := range subtitleUserPerMinute {
		if code, _, _ := e.getSubs("vid00000001", tok, ""); code != 200 {
			t.Fatalf("request %d: %d", i, code)
		}
	}
	code, h, _ := e.getSubs("vid00000001", tok, "")
	if code != 429 || h.Get("Retry-After") != "60" {
		t.Fatalf("over the minute limit: %d %v", code, h)
	}
}

// Unpublished or broken tracks: not found, or an internal error, never a partial track.
func TestSubtitleTrackStates(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	const tok = "dev:substates"
	get := func(id string) int {
		e.rdb.FlushDB(ctx)
		code, _, _ := e.getSubs(id, tok, "")
		return code
	}
	e.exec(`UPDATE subtitle_tracks SET status = 'needs_review' WHERE video_id = 'vid00000001' AND lang = 'en'`)
	if code := get("vid00000001"); code != 404 {
		t.Fatalf("unpublished: %d", code)
	}
	e.exec(`UPDATE subtitle_tracks SET cues = '[{"i":"x"}]' WHERE video_id = 'vid00000002' AND lang = 'en'`)
	if code := get("vid00000002"); code != 500 {
		t.Fatalf("broken en: %d", code)
	}
	e.exec(`UPDATE subtitle_tracks SET cues = '[{"i":"x"}]' WHERE video_id = 'vid00000003' AND lang = 'vi'`)
	if code := get("vid00000003"); code != 500 {
		t.Fatalf("broken vi: %d", code)
	}
	e.exec(`UPDATE subtitle_tracks SET status = 'published' WHERE video_id = 'vid00000001' AND lang = 'en'`)

	// The translation cannot be read: the English half is not served alone.
	restore := e.failRows("subtitle_tracks", "lang = 'vi'")
	defer restore()
	e.rdb.FlushDB(ctx)
	if code, _, _ := e.getSubs("vid00000001", tok, ""); code != 500 {
		t.Fatalf("vi down: %d", code)
	}
}

// A preview is cut from the cached full track; garbage in that cache is an error.
func TestSubtitlePreviewBadCache(t *testing.T) {
	e := setup(t)
	must(t, e.rdb.Set(context.Background(), "subs:vid00000001:vi", "{not json", time.Minute).Err())
	if code, _, _ := e.getSubs("vid00000001", "", ""); code != 500 {
		t.Fatalf("bad cache: %d", code)
	}
}
