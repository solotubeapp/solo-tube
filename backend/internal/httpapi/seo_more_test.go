package httpapi

import (
	"encoding/json"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// Empty lists are [] in public JSON, never null (the web pages iterate them).
func TestPublicEmptyLists(t *testing.T) {
	if c := toPublicCard(store.VideoCard{}); c.TopicIDs == nil {
		t.Fatal("nil topic ids")
	}
	e := setup(t)
	e.exec(`DELETE FROM video_topics WHERE video_id = 'vid00000003'`)
	e.exec(`UPDATE subtitle_tracks SET status = 'draft' WHERE video_id = 'vid00000003'`)
	var v struct {
		Video map[string]json.RawMessage `json:"video"`
	}
	if code := e.do("GET", "/v1/public/videos/vid00000003", "", nil, &v); code != 200 ||
		string(v.Video["subtitle_languages"]) != "[]" || string(v.Video["topic_ids"]) != "[]" {
		t.Fatalf("no languages: %d %s %s", code, v.Video["subtitle_languages"], v.Video["topic_ids"])
	}

	// No ready video at all: an empty sitemap.
	e.exec(`UPDATE channels SET status = 'paused'`)
	var sm map[string]json.RawMessage
	if code := e.do("GET", "/v1/public/sitemap", "", nil, &sm); code != 200 || string(sm["videos"]) != "[]" || string(sm["channels"]) != "[]" {
		t.Fatalf("empty sitemap: %d %s", code, sm)
	}
}

// A channel's sitemap date is its most recently changed video, whatever the order.
func TestSitemapChannelDate(t *testing.T) {
	e := setup(t)
	later := time.Now().Add(time.Hour).UTC().Truncate(time.Second)
	e.exec(`UPDATE videos SET ready_at = now() - interval '1 day' * (CASE id WHEN 'vid00000001' THEN 1 WHEN 'vid00000002' THEN 2 ELSE 3 END),
		updated_at = now() - interval '30 days'`)
	e.exec(`UPDATE videos SET updated_at = $1, ready_at = now() - interval '10 days' WHERE id = 'vid00000003'`, later)
	var sm struct {
		Channels []struct {
			ID        string    `json:"id"`
			UpdatedAt time.Time `json:"updated_at"`
		} `json:"channels"`
	}
	if code := e.do("GET", "/v1/public/sitemap", "", nil, &sm); code != 200 || len(sm.Channels) != 1 || !sm.Channels[0].UpdatedAt.Equal(later) {
		t.Fatalf("sitemap: %d %+v", code, sm)
	}
}

func TestPublicStoreFailures(t *testing.T) {
	e := setup(t)
	if code, _, b := e.raw("GET", "/v1/public/channels/bad", "", "", nil); code != 400 || errCode(b) != "bad_channel_id" {
		t.Fatalf("bad channel: %d %s", code, b)
	}
	for _, c := range []struct{ name, table, like, path string }{
		{"channel videos", "watch_progress", "", "/v1/public/channels/" + testChannel},
		{"topic videos", "video_topics", "", "/v1/public/topics/tech"},
		{"sitemap", "videos", "%GREATEST(COALESCE(v.ready_at%", "/v1/public/sitemap"},
	} {
		t.Run(c.name, func(t *testing.T) {
			e.rdb.FlushDB(t.Context())
			if c.like != "" {
				defer e.failQuery(c.table, c.like)()
			} else {
				e.exec(`ALTER TABLE ` + c.table + ` RENAME TO ` + c.table + `_gone`)
				defer e.exec(`ALTER TABLE ` + c.table + `_gone RENAME TO ` + c.table)
			}
			if code, _, b := e.raw("GET", c.path, "", "", nil); code != 500 || errCode(b) != "internal" {
				t.Fatalf("%d %s", code, b)
			}
		})
	}
}
