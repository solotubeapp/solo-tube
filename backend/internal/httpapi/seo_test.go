package httpapi

import (
	"context"
	"net/http"
	"slices"
	"testing"
)

// The web site's public catalog reads need no token, carry no user fields and are
// CDN-cacheable.
func TestPublicSEOEndpoints(t *testing.T) {
	e := setup(t)
	ctx := context.Background()

	var v struct {
		Video map[string]any `json:"video"`
	}
	if code := e.do("GET", "/v1/public/videos/vid00000001", "", nil, &v); code != 200 {
		t.Fatalf("public video: %d", code)
	}
	if v.Video["title"] != "Video vid00000001" || v.Video["cefr"] != "B1" {
		t.Fatalf("public video body: %v", v.Video)
	}
	for _, private := range []string{"position_sec", "completed", "following"} {
		if _, ok := v.Video[private]; ok {
			t.Fatalf("public video leaks %q: %v", private, v.Video)
		}
	}
	if langs, _ := v.Video["subtitle_languages"].([]any); len(langs) != 2 {
		t.Fatalf("subtitle languages: %v", v.Video["subtitle_languages"])
	}
	resp, err := http.Get(e.srv.URL + "/v1/public/videos/vid00000001")
	must(t, err)
	resp.Body.Close()
	if cc := resp.Header.Get("Cache-Control"); cc == "" || cc[:6] != "public" || resp.Header.Get("ETag") == "" {
		t.Fatalf("public video not cacheable: %q etag=%q", cc, resp.Header.Get("ETag"))
	}
	if code := e.do("GET", "/v1/public/videos/vid00000009", "", nil, nil); code != 404 {
		t.Fatalf("unknown video: %d", code)
	}
	if code := e.do("GET", "/v1/public/videos/bad!", "", nil, nil); code != 400 {
		t.Fatalf("bad video id: %d", code)
	}

	var ch struct {
		Channel map[string]any   `json:"channel"`
		Videos  []map[string]any `json:"videos"`
	}
	if code := e.do("GET", "/v1/public/channels/UCtest00000000000000000a", "", nil, &ch); code != 200 {
		t.Fatalf("public channel: %d", code)
	}
	if ch.Channel["title"] != "Test Channel" || len(ch.Videos) != 3 || ch.Videos[0]["id"] != "vid00000001" {
		t.Fatalf("public channel body: %v %v", ch.Channel, ch.Videos)
	}
	if _, ok := ch.Channel["following"]; ok {
		t.Fatalf("public channel leaks following: %v", ch.Channel)
	}
	if code := e.do("GET", "/v1/public/channels/UCtest00000000000000000z", "", nil, nil); code != 404 {
		t.Fatalf("unknown channel: %d", code)
	}

	var tp struct {
		Topic  map[string]any   `json:"topic"`
		Videos []map[string]any `json:"videos"`
	}
	if code := e.do("GET", "/v1/public/topics/tech", "", nil, &tp); code != 200 || tp.Topic["name"] != "Tech & AI" || len(tp.Videos) != 3 {
		t.Fatalf("public topic: %d %v %d videos", code, tp.Topic, len(tp.Videos))
	}
	if code := e.do("GET", "/v1/public/topics/food", "", nil, &tp); code != 200 || len(tp.Videos) != 0 {
		t.Fatalf("empty topic: %d %d videos", code, len(tp.Videos))
	}
	if code := e.do("GET", "/v1/public/topics/nope", "", nil, nil); code != 404 {
		t.Fatalf("unknown topic: %d", code)
	}
	if code := e.do("GET", "/v1/public/topics/Bad_Slug", "", nil, nil); code != 400 {
		t.Fatalf("bad topic slug: %d", code)
	}

	var sm struct {
		Videos   []map[string]any `json:"videos"`
		Channels []map[string]any `json:"channels"`
		Topics   []string         `json:"topics"`
	}
	if code := e.do("GET", "/v1/public/sitemap", "", nil, &sm); code != 200 {
		t.Fatalf("sitemap: %d", code)
	}
	if len(sm.Videos) != 3 || len(sm.Channels) != 1 || len(sm.Topics) != 9 || sm.Topics[0] != "business" || slices.Contains(sm.Topics, "tv") {
		t.Fatalf("sitemap body: %+v", sm)
	}
	if n, _ := e.rdb.Exists(ctx, sitemapCacheKey).Result(); n != 1 {
		t.Fatal("sitemap not cached")
	}

	// A paused channel disappears from the public site.
	_, err = e.st.Pool.Exec(ctx, `UPDATE channels SET status = 'paused'`)
	must(t, err)
	e.rdb.Del(ctx, sitemapCacheKey)
	if code := e.do("GET", "/v1/public/videos/vid00000001", "", nil, nil); code != 404 {
		t.Fatalf("video of paused channel: %d", code)
	}
	if code := e.do("GET", "/v1/public/topics/tech", "", nil, &tp); code != 200 || len(tp.Videos) != 0 {
		t.Fatalf("topic lists paused channel: %d videos", len(tp.Videos))
	}
	if code := e.do("GET", "/v1/public/sitemap", "", nil, &sm); code != 200 || len(sm.Videos) != 0 || len(sm.Channels) != 0 {
		t.Fatalf("sitemap lists paused channel: %+v", sm)
	}
}
