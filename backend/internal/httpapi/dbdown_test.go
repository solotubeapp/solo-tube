package httpapi

import (
	"encoding/json"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/explain"
)

// When the database goes away under a running server, every endpoint answers a clean
// JSON error (500 internal, or the endpoint's documented degraded answer) instead of
// panicking, hanging or answering 200 with partial data. The user and device caches
// are warmed first, as on a live server, so requests get past authentication and
// reach each handler's own queries.
func TestEndpointsWhenDatabaseIsDown(t *testing.T) {
	e := setup(t)
	const tok = "dev:dbdown"
	if code := e.do("PATCH", "/v1/me", tok, map[string]any{"native_lang": "vi", "level": 5, "topics": []int{1, 2, 3}, "onboarded": true}, nil); code != 200 {
		t.Fatalf("warm up: %d", code)
	}
	e.api.Explain = &explain.Service{Store: e.st, Explainer: &explain.Explainer{LLM: noLLM{}, Model: "fake", Timeout: time.Second}}
	e.st.Pool.Close()

	now := time.Now().UTC()
	day := now.Format(time.DateOnly)
	type req struct {
		method, path string
		body         any
		want         int // 0 = 500
	}
	reqs := []req{
		{"GET", "/v1/me", nil, 0},
		{"PATCH", "/v1/me", map[string]any{"level": 6}, 0},
		{"DELETE", "/v1/me", map[string]any{}, 0},
		{"POST", "/v1/me/merge", map[string]any{"guest_token": "dev:anon-x"}, 0},
		{"GET", "/v1/me/settings", nil, 0},
		{"PATCH", "/v1/me/settings", map[string]any{"rate": 1}, 0},
		{"GET", "/v1/feed/for_you", nil, 0},
		{"GET", "/v1/feed/trending", nil, 0},
		{"GET", "/v1/feed/following", nil, 0},
		{"GET", "/v1/continue", nil, 0},
		{"GET", "/v1/videos/vid00000001", nil, 0},
		{"GET", "/v1/videos/vid00000001/related", nil, 0},
		{"PUT", "/v1/videos/vid00000001/progress", map[string]any{"position_sec": 10, "duration_sec": 300}, 0},
		{"POST", "/v1/videos/vid00000001/feedback", map[string]any{"type": "too_hard"}, 0},
		{"PUT", "/v1/channels/UCtest00000000000000000a/follow", nil, 0},
		{"DELETE", "/v1/channels/UCtest00000000000000000a/follow", nil, 0},
		{"GET", "/v1/dictionary/zebra", nil, 0},
		{"POST", "/v1/events", map[string]any{"batch_id": "0190a3c4-0000-7000-8000-0000000000aa", "events": []map[string]any{{
			"event_id": "01a2895a-a1de-73b9-89f0-8cfd6fef5600", "type": "video_start", "video_id": "vid00000001"}}}, 0},
		{"GET", "/v1/words", nil, 0},
		{"PUT", "/v1/words/zebra", map[string]any{}, 0},
		{"DELETE", "/v1/words/zebra", nil, 0},
		{"POST", "/v1/words/reviews", map[string]any{"reviews": []any{map[string]any{"id": "0190a3c4-0000-7000-8000-0000000000ab", "lemma": "zebra", "rating": 3, "reviewed_at": now, "card": map[string]any{"state": 2, "due": now}}}}, 0},
		{"POST", "/v1/streak/activity", map[string]any{"tz_offset": 420, "days": []map[string]any{{"day": day, "watch_sec": 60}}}, 0},
		{"GET", "/v1/streak", nil, 0},
		{"GET", "/v1/explain/quota", nil, 0},
		{"POST", "/v1/explain", map[string]any{"video_id": "vid00000001", "cue": 1, "lang": "vi", "idempotency_key": "key-12345678"}, 0},
		{"POST", "/v1/explain/0190a3c4-0000-7000-8000-000000000001/followup", map[string]any{"question": "why?", "idempotency_key": "key-12345679"}, 0},
		{"GET", "/v1/dictation/today?tz_offset=420", nil, 0},
		{"POST", "/v1/dictation/done", map[string]any{"day": day, "tz_offset": 420, "key": "vid00000001:1", "correct": 1, "total": 2}, 0},
		{"GET", "/v1/dictation/sources", nil, 0},
		{"GET", "/v1/clips/feed/for_you", nil, 0},
		{"GET", "/v1/clips/feed/following", nil, 0},
		{"GET", "/v1/clips/saved", nil, 0},
		{"GET", "/v1/videos/vid00000001/clips", nil, 0},
		{"PUT", "/v1/clips/0190a3c4-0000-7000-8000-0000000000cc/save", nil, 0},
		{"DELETE", "/v1/clips/0190a3c4-0000-7000-8000-0000000000cc/save", nil, 0},
		{"GET", "/v1/clips/0190a3c4-0000-7000-8000-0000000000cc", nil, 0},
		{"GET", "/v1/search?q=zebra", nil, 0},
		{"GET", "/v1/search/suggest?q=zeb", nil, 0},
		{"GET", "/v1/channels/UCtest00000000000000000a", nil, 0},
		{"GET", "/v1/channels/UCtest00000000000000000a/videos", nil, 0},
		{"PUT", "/v1/channels/UCtest00000000000000000a/mute", nil, 0},
		{"DELETE", "/v1/channels/UCtest00000000000000000a/mute", nil, 0},
		{"GET", "/v1/me/following", nil, 0},
		{"PUT", "/v1/me/push-token", map[string]any{"token": strings.Repeat("t", 40), "platform": "android"}, 0},
		{"DELETE", "/v1/me/push-token", nil, 0},
		{"GET", "/v1/me/notification-settings", nil, 0},
		{"PATCH", "/v1/me/notification-settings", map[string]any{"enabled": false}, 0},
		{"GET", "/v1/notifications", nil, 0},
		{"GET", "/v1/notifications/unread-count", nil, 0},
		{"POST", "/v1/notifications/read", map[string]any{"all": true}, 0},
		{"GET", "/v1/me/saved-videos", nil, 0},
		{"PUT", "/v1/videos/vid00000001/save", nil, 0},
		{"DELETE", "/v1/videos/vid00000001/save", nil, 0},
		{"GET", "/v1/me/history", nil, 0},
		{"GET", "/v1/me/watch-time", nil, 0},
		{"GET", "/v1/channels/UCtest00000000000000000a/clips", nil, 0},
		{"GET", "/v1/channels/UCtest00000000000000000a/words", nil, 0},
		{"GET", "/v1/me/entitlement", nil, 0},
		{"GET", "/v1/translations/quota", nil, 0},
		{"GET", "/v1/me/stats", nil, 0},
		{"GET", "/v1/me/devices", nil, 0},
		{"POST", "/v1/me/devices/claim", map[string]any{}, 0},
		{"DELETE", "/v1/me/devices/other-device", nil, 0},
		{"GET", "/v1/referral", nil, 0},
		{"POST", "/v1/referral/redeem", map[string]any{"code": "ABCDEFGH"}, 0},
		{"POST", "/v1/links", map[string]any{"kind": "video", "video_id": "vid00000001"}, 0},
		{"GET", "/v1/channel-vote", nil, 0},
		{"POST", "/v1/channel-vote/suggestions", map[string]any{"input": "@somechannel"}, 0},
		{"PUT", "/v1/channel-vote/suggestions/1/vote", nil, 0},
		{"DELETE", "/v1/channel-vote/suggestions/1/vote", nil, 0},
		{"POST", "/v1/videos/vid00000001/unavailable", map[string]any{"reason": "region"}, 0},
		// Public reads.
		{"GET", "/v1/topics", nil, 0},
		{"GET", "/v1/links/abcdef12", nil, 0},
		{"GET", "/v1/config/theme", nil, 200}, // degrades to "no theme"
		{"GET", "/v1/config/theme/tet/playlist", nil, 0},
		{"GET", "/v1/public/videos/vid00000001", nil, 0},
		{"GET", "/v1/public/channels/UCtest00000000000000000a", nil, 0},
		{"GET", "/v1/public/topics/tech", nil, 0},
		{"GET", "/v1/public/sitemap", nil, 0},
		{"GET", "/v1/videos/vid00000001/subtitles?lang=vi", nil, 0},
		{"GET", "/readyz", nil, http.StatusServiceUnavailable},
	}
	for _, r := range reqs {
		want := r.want
		if want == 0 {
			want = http.StatusInternalServerError
		}
		var body map[string]any
		tokn := tok
		if strings.HasPrefix(r.path, "/v1/public") || strings.HasPrefix(r.path, "/v1/topics") || strings.HasPrefix(r.path, "/v1/config") ||
			strings.HasPrefix(r.path, "/v1/links/") || strings.Contains(r.path, "/subtitles") || r.path == "/readyz" {
			tokn = ""
		}
		code := e.do(r.method, r.path, tokn, r.body, &body)
		if code != want {
			t.Errorf("%s %s: %d, want %d (%v)", r.method, r.path, code, want, body)
			continue
		}
		if code >= 400 {
			if _, ok := body["error"]; !ok {
				b, _ := json.Marshal(body)
				t.Errorf("%s %s: no error envelope: %s", r.method, r.path, b)
			}
		}
	}
}
