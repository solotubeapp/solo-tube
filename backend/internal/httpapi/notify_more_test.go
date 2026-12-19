package httpapi

import (
	"fmt"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/notify"
)

func TestNotifyRequestValidation(t *testing.T) {
	e := setup(t)
	const tok = "dev:notifyval"
	for _, c := range []struct {
		method, path, body string
		headers            map[string]string
		status             int
		code               string
	}{
		{"GET", "/v1/channels/bad/videos", "", nil, 400, "bad_channel_id"},
		{"PUT", "/v1/channels/bad/mute", "", nil, 400, "bad_channel_id"},
		{"PUT", "/v1/me/push-token", `{"token":`, nil, 400, "bad_request"},
		{"PUT", "/v1/me/push-token", `{"token":"` + strings.Repeat("t", 30) + `","utc_offset_min":900}`, nil, 400, "bad_offset"},
		{"DELETE", "/v1/me/push-token", "", map[string]string{"X-Device-Id": ""}, 400, "device_id_required"},
		{"POST", "/v1/notifications/read", `{"ids":`, nil, 400, "bad_request"},
		{"POST", "/v1/notifications/read", `{"ids":[` + strings.TrimSuffix(strings.Repeat("1,", 501), ",") + `]}`, nil, 400, "too_many_ids"},
		{"GET", "/v1/notifications?cursor=-3", "", nil, 400, "bad_cursor"},
	} {
		code, _, b := e.raw(c.method, c.path, tok, c.body, c.headers)
		if code != c.status || errCode(b) != c.code {
			t.Errorf("%s %s: %d %s, want %d %s", c.method, c.path, code, b, c.status, c.code)
		}
	}
}

// A push token is saved even when the offset that came with it cannot be: the
// request fails so the app retries both.
func TestPushTokenOffsetFailure(t *testing.T) {
	e := setup(t)
	const tok = "dev:pushoff"
	e.userID(tok)
	e.exec(`ALTER TABLE notification_prefs RENAME TO notification_prefs_gone`)
	code, _, b := e.raw("PUT", "/v1/me/push-token", tok, `{"token":"`+strings.Repeat("t", 30)+`","utc_offset_min":420}`, nil)
	if code != 500 || errCode(b) != "internal" {
		t.Fatalf("offset failure: %d %s", code, b)
	}
}

func TestInboxPages(t *testing.T) {
	e := setup(t)
	const tok = "dev:inboxpages"
	user := e.userID(tok)
	// 25 ready videos, each with a notification.
	e.exec(`INSERT INTO videos SELECT (jsonb_populate_record(v, jsonb_build_object('id', 'inbox' || lpad(g::text, 6, '0')))).*
		FROM videos v, generate_series(1, 25) g WHERE v.id = 'vid00000001'`)
	e.exec(`INSERT INTO notifications (user_id, kind, channel_id, video_id) SELECT $1, 'new_video', $2, 'inbox' || lpad(g::text, 6, '0')
		FROM generate_series(1, 25) g`, user, testChannel)
	type page struct {
		Items []struct {
			ID int64 `json:"id"`
		} `json:"items"`
		Next   string `json:"next_cursor"`
		Unread int    `json:"unread_count"`
	}
	var p1, p2 page
	if code := e.do("GET", "/v1/notifications", tok, nil, &p1); code != 200 || len(p1.Items) != pageSize || p1.Next == "" || p1.Unread != 25 {
		t.Fatalf("page 1: %d %d items next %q unread %d", code, len(p1.Items), p1.Next, p1.Unread)
	}
	if p1.Next != fmt.Sprint(p1.Items[pageSize-1].ID) {
		t.Fatalf("cursor %s is not the last id %d", p1.Next, p1.Items[pageSize-1].ID)
	}
	if code := e.do("GET", "/v1/notifications?cursor="+p1.Next, tok, nil, &p2); code != 200 || len(p2.Items) != 5 || p2.Next != "" ||
		p2.Items[0].ID >= p1.Items[pageSize-1].ID {
		t.Fatalf("page 2: %d %+v", code, p2)
	}

	restore := e.failQuery("notifications", "%SELECT count(*) FROM notifications n%")
	if code, _, b := e.raw("GET", "/v1/notifications", tok, "", nil); code != 500 || errCode(b) != "internal" {
		t.Fatalf("unread count down: %d %s", code, b)
	}
	restore()
	e.exec(`ALTER TABLE notifications RENAME TO notifications_gone`)
	if code, _, b := e.raw("GET", "/v1/notifications", tok, "", nil); code != 500 || errCode(b) != "internal" {
		t.Fatalf("inbox down: %d %s", code, b)
	}
}

func TestWebSubErrors(t *testing.T) {
	e := setup(t)
	clk := &clock{t: time.Now()}
	svc, _, _ := newNotify(t, e, clk)
	token := notify.CallbackToken(svc.Cfg.Secret, testChannel)
	secret := notify.ChannelSecret(svc.Cfg.Secret, testChannel)
	cb := "channel_id=" + testChannel + "&token=" + token
	post := func(body string) int {
		req, _ := http.NewRequest("POST", e.srv.URL+"/webhooks/youtube/websub?"+cb, strings.NewReader(body))
		req.Header.Set("X-Hub-Signature", hubSign(secret, body))
		resp, err := http.DefaultClient.Do(req)
		must(t, err)
		resp.Body.Close()
		return resp.StatusCode
	}

	// More than 1 MiB is refused before the signature is checked.
	if code := post(strings.Repeat("x", 1<<20+1)); code != http.StatusRequestEntityTooLarge {
		t.Fatalf("large push: %d", code)
	}

	// The feeds table is unreadable: verification and pushes answer 5xx so the hub retries.
	e.exec(`ALTER TABLE channel_feeds RENAME TO channel_feeds_gone`)
	verify := cb + "&hub.mode=subscribe&hub.challenge=abc&hub.topic=" + notify.TopicURL(testChannel)
	resp, err := http.Get(e.srv.URL + "/webhooks/youtube/websub?" + verify)
	must(t, err)
	resp.Body.Close()
	if resp.StatusCode != 500 {
		t.Fatalf("verify with store down: %d", resp.StatusCode)
	}
	if code := post(feedFor(testChannel, entry("pushvideo02", testChannel, clk.now()))); code != 500 {
		t.Fatalf("push with store down: %d", code)
	}
	e.exec(`ALTER TABLE channel_feeds_gone RENAME TO channel_feeds`)

	// Without WebSub configured, pushes are not found either.
	e.api.Notify = nil
	if code := post("x"); code != 404 {
		t.Fatalf("push with websub off: %d", code)
	}
}
