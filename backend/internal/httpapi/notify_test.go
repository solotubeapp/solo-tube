package httpapi

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha1" //nolint:gosec // the WebSub hub's algorithm
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/hibiken/asynq"

	"github.com/solotubeapp/solo-tube/backend/internal/config"
	"github.com/solotubeapp/solo-tube/backend/internal/notify"
	"github.com/solotubeapp/solo-tube/backend/internal/pipeline"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/youtube"
)

const testChannel = "UCtest00000000000000000a"

// fakeIngester records what detection asked to ingest.
type fakeIngester struct {
	mu    sync.Mutex
	calls map[string][]string
}

func (f *fakeIngester) IngestVideos(_ context.Context, ch string, ids []string) (int, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.calls == nil {
		f.calls = map[string][]string{}
	}
	f.calls[ch] = append(f.calls[ch], ids...)
	return len(ids), nil
}

// fakeSender records pushes; tokens listed in dead report "unregistered".
type fakeSender struct {
	mu    sync.Mutex
	sent  []sentPush
	dead  map[string]bool
	fail  bool // every token fails transiently
	calls int
}

type sentPush struct {
	tokens []string
	msg    notify.Message
}

func (f *fakeSender) Send(_ context.Context, tokens []string, m notify.Message) ([]notify.Result, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.calls++
	var out []notify.Result
	var ok []string
	for _, t := range tokens {
		switch {
		case f.dead[t]:
			out = append(out, notify.Result{Token: t, Err: fmt.Errorf("unregistered"), Invalid: true})
		case f.fail:
			out = append(out, notify.Result{Token: t, Err: fmt.Errorf("unavailable")})
		default:
			out = append(out, notify.Result{Token: t})
			ok = append(ok, t)
		}
	}
	if len(ok) > 0 {
		f.sent = append(f.sent, sentPush{tokens: ok, msg: m})
	}
	return out, nil
}

type clock struct {
	mu sync.Mutex
	t  time.Time
}

func (c *clock) now() time.Time  { c.mu.Lock(); defer c.mu.Unlock(); return c.t }
func (c *clock) set(t time.Time) { c.mu.Lock(); c.t = t; c.mu.Unlock() }

func newNotify(t *testing.T, e *env, clk *clock) (*notify.Service, *fakeIngester, *fakeSender) {
	t.Helper()
	ropt, err := asynq.ParseRedisURI(os.Getenv("TEST_REDIS_URL"))
	must(t, err)
	q := asynq.NewClient(ropt)
	t.Cleanup(func() { q.Close() })
	cfg := notify.DefaultConfig()
	cfg.CallbackURL = e.srv.URL + "/webhooks/youtube/websub"
	cfg.Secret = []byte("test-master-secret-0123456789abcdef")
	ing, snd := &fakeIngester{}, &fakeSender{dead: map[string]bool{}}
	svc := &notify.Service{Store: e.st, Queue: q, Ingest: ing, Sender: snd, Cfg: cfg,
		Log: slog.New(slog.NewTextHandler(tlog{t}, &slog.HandlerOptions{Level: slog.LevelWarn})), Now: clk.now}
	e.api.Notify = svc
	return svc, ing, snd
}

func (e *env) userID(token string) uuid.UUID {
	e.t.Helper()
	e.do("GET", "/v1/me", token, nil, nil)
	id, err := e.st.UserIDByFirebaseUID(context.Background(), token)
	must(e.t, err)
	return id
}

// doDevice is do() with an X-Device-Id header.
func (e *env) doDevice(method, path, token, device string, body any, out any) int {
	e.t.Helper()
	var rd io.Reader
	if body != nil {
		b, _ := json.Marshal(body)
		rd = bytes.NewReader(b)
	}
	req, _ := http.NewRequest(method, e.srv.URL+path, rd)
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", "application/json")
	if device != "" {
		req.Header.Set("X-Device-Id", device)
	}
	resp, err := http.DefaultClient.Do(req)
	must(e.t, err)
	defer resp.Body.Close()
	raw, _ := io.ReadAll(resp.Body)
	if out != nil && len(raw) > 0 {
		must(e.t, json.Unmarshal(raw, out))
	}
	return resp.StatusCode
}

func pendingTasks(t *testing.T, queue string) []*asynq.TaskInfo {
	t.Helper()
	ropt, _ := asynq.ParseRedisURI(os.Getenv("TEST_REDIS_URL"))
	in := asynq.NewInspector(ropt)
	defer in.Close()
	ts, err := in.ListPendingTasks(queue)
	if err != nil && !strings.Contains(err.Error(), "not found") {
		t.Fatal(err)
	}
	return ts
}

func feedFor(channel string, entries ...string) string {
	var b strings.Builder
	b.WriteString(`<?xml version="1.0"?><feed xmlns:yt="http://www.youtube.com/xml/schemas/2015" xmlns="http://www.w3.org/2005/Atom">`)
	b.WriteString(`<yt:channelId>` + channel + `</yt:channelId>`)
	for _, e := range entries {
		b.WriteString(e)
	}
	b.WriteString(`</feed>`)
	return b.String()
}

func entry(videoID, channel string, published time.Time) string {
	return fmt.Sprintf(`<entry><yt:videoId>%s</yt:videoId><yt:channelId>%s</yt:channelId><title>T %s</title>`+
		`<link rel="alternate" href="https://www.youtube.com/watch?v=%s"/><published>%s</published></entry>`,
		videoID, channel, videoID, videoID, published.Format(time.RFC3339))
}

func hubSign(secret, body string) string {
	m := hmac.New(sha1.New, []byte(secret))
	io.WriteString(m, body)
	return "sha1=" + hex.EncodeToString(m.Sum(nil))
}

func TestWebSubFlow(t *testing.T) {
	e := setup(t)
	clk := &clock{t: time.Now().UTC().Truncate(time.Second)}
	svc, _, _ := newNotify(t, e, clk)
	ctx := context.Background()

	var mu sync.Mutex
	var hubForms []url.Values
	hub := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		must(t, r.ParseForm())
		mu.Lock()
		hubForms = append(hubForms, r.PostForm)
		mu.Unlock()
		w.WriteHeader(http.StatusAccepted)
	}))
	defer hub.Close()
	svc.Cfg.HubURL = hub.URL

	must(t, svc.RenewSubscriptions(ctx))
	if len(hubForms) != 0 {
		t.Fatal("nobody follows the channel yet: nothing to subscribe")
	}
	e.do("PUT", "/v1/channels/"+testChannel+"/follow", "dev:alice", nil, nil)
	must(t, svc.RenewSubscriptions(ctx))
	if len(hubForms) != 1 {
		t.Fatalf("hub requests = %d", len(hubForms))
	}
	f := hubForms[0]
	secret := notify.ChannelSecret(svc.Cfg.Secret, testChannel)
	if f.Get("hub.mode") != "subscribe" || f.Get("hub.topic") != notify.TopicURL(testChannel) || f.Get("hub.secret") != secret ||
		f.Get("hub.callback") != svc.Cfg.CallbackURL+"?channel_id="+testChannel || f.Get("hub.lease_seconds") != "432000" || f.Get("hub.verify") != "async" {
		t.Fatalf("subscribe form = %v", f)
	}
	// Asked recently: not asked again before RetryAfter.
	must(t, svc.RenewSubscriptions(ctx))
	if len(hubForms) != 1 {
		t.Fatal("re-requested within the retry window")
	}

	get := func(q url.Values) (int, string) {
		resp, err := http.Get(e.srv.URL + "/webhooks/youtube/websub?" + q.Encode())
		must(t, err)
		defer resp.Body.Close()
		b, _ := io.ReadAll(resp.Body)
		return resp.StatusCode, string(b)
	}
	verify := url.Values{"channel_id": {testChannel}, "hub.mode": {"subscribe"}, "hub.topic": {notify.TopicURL(testChannel)},
		"hub.challenge": {"chal-123"}, "hub.lease_seconds": {"432000"}}
	if code, body := get(verify); code != 200 || body != "chal-123" {
		t.Fatalf("verify: %d %q", code, body)
	}
	var state string
	var lease time.Time
	must(t, e.st.Pool.QueryRow(ctx, `SELECT websub_state, websub_lease_until FROM channel_feeds WHERE channel_id = $1`, testChannel).Scan(&state, &lease))
	if state != "active" || lease.Sub(clk.now()) != 432000*time.Second {
		t.Fatalf("state = %s lease = %v", state, lease)
	}
	bad := url.Values{}
	for k, v := range verify {
		bad[k] = v
	}
	bad.Set("hub.topic", notify.TopicURL("UCother0000000000000000b"))
	if code, _ := get(bad); code != 404 {
		t.Fatalf("topic mismatch: %d", code)
	}
	bad.Set("channel_id", "UCother0000000000000000b")
	if code, _ := get(bad); code != 404 {
		t.Fatalf("subscription we never asked for: %d", code)
	}
	unsub := url.Values{"channel_id": {testChannel}, "hub.mode": {"unsubscribe"}, "hub.topic": {notify.TopicURL(testChannel)}, "hub.challenge": {"x"}}
	if code, _ := get(unsub); code != 404 {
		t.Fatalf("unsubscribe of a wanted channel: %d", code)
	}
	// Lease is fresh: no renewal; near expiry: renewed.
	must(t, e.st.Pool.QueryRow(ctx, `UPDATE channel_feeds SET websub_requested_at = now() - interval '1 day' WHERE channel_id = $1 RETURNING 1`, testChannel).Scan(new(int)))
	must(t, svc.RenewSubscriptions(ctx))
	if len(hubForms) != 1 {
		t.Fatal("renewed a fresh lease")
	}
	clk.set(clk.now().Add(4 * 24 * time.Hour))
	must(t, svc.RenewSubscriptions(ctx))
	if len(hubForms) != 2 {
		t.Fatal("lease ending within RenewBefore was not renewed")
	}

	// Pushes: signed body -> ingest task; bad signature -> acknowledged and ignored.
	post := func(sig, body string) int {
		req, _ := http.NewRequest("POST", e.srv.URL+"/webhooks/youtube/websub?channel_id="+testChannel, strings.NewReader(body))
		req.Header.Set("Content-Type", "application/atom+xml")
		if sig != "" {
			req.Header.Set("X-Hub-Signature", sig)
		}
		resp, err := http.DefaultClient.Do(req)
		must(t, err)
		resp.Body.Close()
		return resp.StatusCode
	}
	body := feedFor(testChannel, entry("pushvideo01", testChannel, clk.now().Add(-time.Hour)))
	if code := post("sha1=deadbeef", body); code != 204 {
		t.Fatalf("bad signature: %d", code)
	}
	if code := post("", body); code != 204 {
		t.Fatalf("no signature: %d", code)
	}
	if n := len(pendingTasks(t, "default")); n != 0 {
		t.Fatalf("forged push queued %d tasks", n)
	}
	if code := post(hubSign(secret, body), body); code != 204 {
		t.Fatalf("signed push: %d", code)
	}
	tasks := pendingTasks(t, "default")
	if len(tasks) != 1 || tasks[0].Type != notify.TaskIngest || !strings.Contains(string(tasks[0].Payload), "pushvideo01") {
		t.Fatalf("tasks = %+v", tasks)
	}
	if code := post(hubSign(secret, "garbage"), "garbage"); code != 204 {
		t.Fatalf("signed garbage must be acknowledged: %d", code)
	}
	denied := url.Values{"channel_id": {testChannel}, "hub.mode": {"denied"}, "hub.topic": {notify.TopicURL(testChannel)}}
	if code, _ := get(denied); code != 200 {
		t.Fatalf("denied: %d", code)
	}
	must(t, e.st.Pool.QueryRow(ctx, `SELECT websub_state FROM channel_feeds WHERE channel_id = $1`, testChannel).Scan(&state))
	if state != "denied" {
		t.Fatalf("state after denial = %s", state)
	}

	// Without WebSub configured the endpoint does not exist.
	svc.Cfg.CallbackURL = ""
	if code, _ := get(verify); code != 404 {
		t.Fatalf("websub off: %d", code)
	}
}

func TestRSSPoll(t *testing.T) {
	e := setup(t)
	clk := &clock{t: time.Now().UTC().Add(time.Minute)} // new feed rows are due at the database's now()
	svc, ing, _ := newNotify(t, e, clk)
	svc.Cfg.CallbackURL = "" // RSS only
	ctx := context.Background()

	var mu sync.Mutex
	var seenETag []string
	status := http.StatusOK
	feedSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		seenETag = append(seenETag, r.Header.Get("If-None-Match"))
		if r.URL.Query().Get("channel_id") != testChannel {
			http.NotFound(w, r)
			return
		}
		if status != http.StatusOK {
			w.WriteHeader(status)
			return
		}
		if r.Header.Get("If-None-Match") == `"v1"` {
			w.WriteHeader(http.StatusNotModified)
			return
		}
		w.Header().Set("ETag", `"v1"`)
		w.Header().Set("Last-Modified", "Fri, 18 Dec 2026 01:00:00 GMT")
		io.WriteString(w, feedFor(testChannel,
			entry("rssvideo001", testChannel, clk.now().Add(-2*time.Hour)),
			entry("rssold00001", testChannel, clk.now().Add(-60*24*time.Hour))))
	}))
	defer feedSrv.Close()
	svc.Cfg.FeedURL = feedSrv.URL

	must(t, svc.PollDue(ctx))
	if len(seenETag) != 0 {
		t.Fatal("polled a channel nobody follows")
	}
	e.do("PUT", "/v1/channels/"+testChannel+"/follow", "dev:alice", nil, nil)
	must(t, svc.PollDue(ctx))
	if got := ing.calls[testChannel]; fmt.Sprint(got) != "[rssvideo001]" {
		t.Fatalf("ingested %v, want only the recent upload", got)
	}
	var etag, lastMod string
	var next time.Time
	must(t, e.st.Pool.QueryRow(ctx, `SELECT rss_etag, rss_last_modified, rss_next_poll_at FROM channel_feeds WHERE channel_id = $1`, testChannel).
		Scan(&etag, &lastMod, &next))
	if etag != `"v1"` || lastMod == "" || next.Sub(clk.now()) < 30*time.Minute {
		t.Fatalf("etag=%q lastmod=%q next in %v", etag, lastMod, next.Sub(clk.now()))
	}
	must(t, svc.PollDue(ctx))
	if len(seenETag) != 1 {
		t.Fatal("polled again before it was due")
	}
	clk.set(next.Add(time.Second))
	must(t, svc.PollDue(ctx))
	if len(seenETag) != 2 || seenETag[1] != `"v1"` || len(ing.calls[testChannel]) != 1 {
		t.Fatalf("conditional GET: etags=%v ingested=%v", seenETag, ing.calls)
	}
	// Errors back off without failing the job.
	must(t, e.st.Pool.QueryRow(ctx, `SELECT rss_next_poll_at FROM channel_feeds WHERE channel_id = $1`, testChannel).Scan(&next))
	clk.set(next.Add(time.Second))
	status = http.StatusInternalServerError
	must(t, svc.PollDue(ctx))
	var failures int
	must(t, e.st.Pool.QueryRow(ctx, `SELECT rss_failures, rss_next_poll_at, rss_etag FROM channel_feeds WHERE channel_id = $1`, testChannel).
		Scan(&failures, &next, &etag))
	if failures != 1 || next.Sub(clk.now()) < time.Hour || etag != `"v1"` {
		t.Fatalf("failures=%d next in %v etag=%q", failures, next.Sub(clk.now()), etag)
	}
}

// IngestVideos applies the catalog rules to announced videos.
func TestIngestVideos(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	recent := time.Now().Add(-3 * time.Hour).UTC().Format(time.RFC3339)
	yt := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/videos" {
			http.NotFound(w, r)
			return
		}
		item := func(id, ch, dur, published string) map[string]any {
			return map[string]any{"id": id,
				"snippet":        map[string]any{"channelId": ch, "title": "Title " + id, "publishedAt": published, "liveBroadcastContent": "none"},
				"contentDetails": map[string]any{"duration": dur},
				"status":         map[string]any{"privacyStatus": "public", "embeddable": true}}
		}
		var items []any
		for _, id := range strings.Split(r.URL.Query().Get("id"), ",") {
			switch id {
			case "longvideo01":
				items = append(items, item(id, testChannel, "PT12M3S", recent))
			case "shortvid001":
				items = append(items, item(id, testChannel, "PT45S", recent))
			case "foreignvid1":
				items = append(items, item(id, "UCother0000000000000000b", "PT12M", recent))
			case "oldupload01":
				items = append(items, item(id, testChannel, "PT12M", "2024-01-01T00:00:00Z"))
			}
		}
		json.NewEncoder(w).Encode(map[string]any{"items": items})
	}))
	defer yt.Close()
	client := youtube.New("k")
	client.BaseURL = yt.URL
	p := &pipeline.Pipeline{Cfg: config.Config{}, Store: e.st, YT: client, Log: slog.New(slog.NewTextHandler(tlog{t}, nil))}
	n, err := p.IngestVideos(ctx, testChannel, []string{"longvideo01", "shortvid001", "foreignvid1", "oldupload01", "vid00000001"})
	must(t, err)
	if n != 1 {
		t.Fatalf("queued %d, want 1", n)
	}
	status := func(id string) (s string, prio int) {
		err := e.st.Pool.QueryRow(ctx, `SELECT status, priority FROM videos WHERE id = $1`, id).Scan(&s, &prio)
		if err != nil {
			return "missing", 0
		}
		return
	}
	if s, prio := status("longvideo01"); s != "queued_audio" || prio != 100 {
		t.Fatalf("long upload: %s/%d", s, prio)
	}
	if s, _ := status("shortvid001"); s != "rejected" {
		t.Fatalf("Short: %s", s)
	}
	if s, _ := status("foreignvid1"); s != "missing" {
		t.Fatalf("another channel's video: %s", s)
	}
	if s, _ := status("oldupload01"); s != "discovered" {
		t.Fatalf("old upload must be recorded but not queued: %s", s)
	}
	if s, _ := status("vid00000001"); s != "ready" {
		t.Fatalf("known video touched: %s", s)
	}
	if n, _ := p.IngestVideos(ctx, "UCnotincatalog000000000a", []string{"x1234567890"}); n != 0 {
		t.Fatal("unknown channel ingested")
	}
}

// markFresh makes a seeded video a brand-new upload that just became ready.
func markFresh(t *testing.T, e *env, id string) {
	t.Helper()
	_, err := e.st.Pool.Exec(context.Background(),
		`UPDATE videos SET published_at = now() - interval '2 hours', ready_at = now() WHERE id = $1`, id)
	must(t, err)
}

func pushState(t *testing.T, e *env, user uuid.UUID, video string) string {
	t.Helper()
	var s string
	err := e.st.Pool.QueryRow(context.Background(), `SELECT push_state FROM notifications WHERE user_id = $1 AND video_id = $2`, user, video).Scan(&s)
	if err != nil {
		return "none"
	}
	return s
}

func TestFanOutAndDelivery(t *testing.T) {
	e := setup(t)
	// 10:00 in Vietnam.
	day := time.Date(2026, 12, 18, 3, 0, 0, 0, time.UTC)
	clk := &clock{t: day}
	svc, _, snd := newNotify(t, e, clk)
	ctx := context.Background()

	users := map[string]uuid.UUID{}
	for _, u := range []string{"dev:alice", "dev:bob", "dev:carol", "dev:dave"} {
		users[u] = e.userID(u)
		if code := e.do("PUT", "/v1/channels/"+testChannel+"/follow", u, nil, nil); code != 204 {
			t.Fatalf("follow: %d", code)
		}
	}
	tok := func(n int) string { return fmt.Sprintf("fcm-token-%02d-xxxxxxxxxxxxxxxx", n) }
	if code := e.doDevice("PUT", "/v1/me/push-token", "dev:alice", "", map[string]any{"token": tok(1)}, nil); code != 400 {
		t.Fatalf("token without device id: %d", code)
	}
	if code := e.doDevice("PUT", "/v1/me/push-token", "dev:alice", "phone", map[string]any{"token": "short"}, nil); code != 400 {
		t.Fatalf("junk token: %d", code)
	}
	for _, c := range []struct{ user, device, token string }{
		{"dev:alice", "phone", tok(1)}, {"dev:alice", "tablet", tok(2)}, {"dev:alice", "old", tok(9)},
		{"dev:bob", "phone", tok(3)}, {"dev:carol", "phone", tok(4)},
	} {
		if code := e.doDevice("PUT", "/v1/me/push-token", c.user, c.device, map[string]any{"token": c.token, "platform": "ios", "utc_offset_min": 420}, nil); code != 204 {
			t.Fatalf("push token: %d", code)
		}
	}
	snd.dead[tok(9)] = true
	if code := e.do("PUT", "/v1/channels/"+testChannel+"/mute", "dev:bob", nil, nil); code != 204 {
		t.Fatalf("mute: %d", code)
	}
	if code := e.do("PUT", "/v1/channels/UCother0000000000000000b/mute", "dev:bob", nil, nil); code != 404 {
		t.Fatalf("mute of a channel not followed: %d", code)
	}
	var prefs store.NotificationPrefs
	if code := e.do("PATCH", "/v1/me/notification-settings", "dev:carol", map[string]any{"enabled": false}, &prefs); code != 200 || prefs.Enabled || prefs.ActiveStartMin != 480 {
		t.Fatalf("settings: %d %+v", code, prefs)
	}
	for _, bad := range []map[string]any{{"active_start_min": 1440}, {"utc_offset_min": 900}, {"bogus": 1}} {
		if code := e.do("PATCH", "/v1/me/notification-settings", "dev:carol", bad, nil); code != 400 {
			t.Fatalf("bad settings %v accepted: %d", bad, code)
		}
	}

	// A backfilled old video never notifies; a fresh upload reaches every follower.
	_, err := e.st.Pool.Exec(ctx, `UPDATE videos SET published_at = '2020-01-01' WHERE id = 'vid00000002'`)
	must(t, err)
	if n, err := svc.FanOut(ctx, "vid00000002"); err != nil || n != 0 {
		t.Fatalf("old video fanned out to %d (%v)", n, err)
	}
	markFresh(t, e, "vid00000001")
	if n, err := svc.FanOut(ctx, "vid00000001"); err != nil || n != 4 {
		t.Fatalf("fan-out: %d %v", n, err)
	}
	if n, err := svc.FanOut(ctx, "vid00000001"); err != nil || n != 4 {
		t.Fatalf("re-run: %d %v", n, err)
	}
	var rows int
	must(t, e.st.Pool.QueryRow(ctx, `SELECT count(*) FROM notifications`).Scan(&rows))
	if rows != 4 {
		t.Fatalf("fan-out is not idempotent: %d rows", rows)
	}

	// Inside the batching window nothing is sent yet.
	must(t, svc.DeliverAll(ctx))
	if len(snd.sent) != 0 {
		t.Fatal("sent inside the batching window")
	}
	clk.set(day.Add(11 * time.Minute))
	must(t, svc.DeliverAll(ctx))
	if len(snd.sent) != 1 || len(snd.sent[0].tokens) != 2 || snd.sent[0].msg.Data["route"] != "/watch/vid00000001" ||
		snd.sent[0].msg.Title != "Test Channel posted a new video" {
		t.Fatalf("sent = %+v", snd.sent)
	}
	for user, want := range map[string]string{"dev:alice": "sent", "dev:bob": "muted", "dev:carol": "off", "dev:dave": "no_device"} {
		if got := pushState(t, e, users[user], "vid00000001"); got != want {
			t.Errorf("%s: push_state %s, want %s", user, got, want)
		}
	}
	var dead int
	must(t, e.st.Pool.QueryRow(ctx, `SELECT count(*) FROM user_devices WHERE push_token = $1`, tok(9)).Scan(&dead))
	if dead != 0 {
		t.Fatal("unregistered token was not removed")
	}
	must(t, svc.DeliverAll(ctx))
	if len(snd.sent) != 1 {
		t.Fatal("sent twice")
	}

	// The inbox shows it for everyone (mute only silences the push).
	var inbox struct {
		Items []struct {
			ID    int64  `json:"id"`
			Kind  string `json:"kind"`
			Read  bool   `json:"read"`
			Video *struct {
				ID string `json:"id"`
			} `json:"video"`
			Channel struct {
				Title string `json:"title"`
			} `json:"channel"`
		} `json:"items"`
		Unread     int    `json:"unread_count"`
		NextCursor string `json:"next_cursor"`
	}
	if code := e.do("GET", "/v1/notifications", "dev:bob", nil, &inbox); code != 200 || len(inbox.Items) != 1 || inbox.Unread != 1 ||
		inbox.Items[0].Video == nil || inbox.Items[0].Video.ID != "vid00000001" || inbox.Items[0].Channel.Title != "Test Channel" || inbox.Items[0].Read {
		t.Fatalf("inbox: %d %+v", code, inbox)
	}
	var cnt struct {
		Unread int `json:"unread_count"`
	}
	if code := e.do("POST", "/v1/notifications/read", "dev:bob", map[string]any{"ids": []int64{inbox.Items[0].ID}}, &cnt); code != 200 || cnt.Unread != 0 {
		t.Fatalf("mark read: %d %+v", code, cnt)
	}
	// Someone else's ids are not touched.
	if e.do("POST", "/v1/notifications/read", "dev:alice", map[string]any{"ids": []int64{inbox.Items[0].ID}}, &cnt); cnt.Unread != 1 {
		t.Fatalf("alice unread = %d", cnt.Unread)
	}
	if e.do("POST", "/v1/notifications/read", "dev:alice", map[string]any{"all": true}, &cnt); cnt.Unread != 0 {
		t.Fatalf("mark all: %+v", cnt)
	}
	if code := e.do("GET", "/v1/notifications?cursor=abc", "dev:bob", nil, nil); code != 400 {
		t.Fatalf("bad cursor: %d", code)
	}

	// Following list shows the mute; unmute works.
	var following struct {
		Items []struct {
			ID    string `json:"id"`
			Muted bool   `json:"muted"`
		} `json:"items"`
	}
	if e.do("GET", "/v1/me/following", "dev:bob", nil, &following); len(following.Items) != 1 || !following.Items[0].Muted {
		t.Fatalf("following: %+v", following)
	}
	e.do("DELETE", "/v1/channels/"+testChannel+"/mute", "dev:bob", nil, nil)
	if e.do("GET", "/v1/me/following", "dev:bob", nil, &following); following.Items[0].Muted {
		t.Fatal("unmute failed")
	}

	// Quiet hours: a video ready at 23:00 local waits until 08:00.
	markFresh(t, e, "vid00000002")
	clk.set(time.Date(2026, 12, 18, 16, 0, 0, 0, time.UTC)) // 23:00 local
	if _, err := svc.FanOut(ctx, "vid00000002"); err != nil {
		t.Fatal(err)
	}
	clk.set(time.Date(2026, 12, 18, 16, 30, 0, 0, time.UTC))
	must(t, svc.DeliverAll(ctx))
	if len(snd.sent) != 1 || pushState(t, e, users["dev:alice"], "vid00000002") != "pending" {
		t.Fatal("pushed during quiet hours")
	}
	clk.set(time.Date(2026, 12, 19, 1, 5, 0, 0, time.UTC)) // 08:05 local next day
	must(t, svc.DeliverAll(ctx))
	if len(snd.sent) != 3 || pushState(t, e, users["dev:alice"], "vid00000002") != "sent" {
		t.Fatalf("queued push not delivered in the morning: %d sent", len(snd.sent))
	}

	// Daily cap: three pushes today already (one at 08:05 + two seeded) -> the next waits.
	for range 2 {
		_, err := e.st.Pool.Exec(ctx, `INSERT INTO push_sends (user_id, sent_at, notification_ids, devices) VALUES ($1, $2, '{}', 1)`,
			users["dev:alice"], clk.now())
		must(t, err)
	}
	markFresh(t, e, "vid00000003")
	if _, err := svc.FanOut(ctx, "vid00000003"); err != nil {
		t.Fatal(err)
	}
	clk.set(clk.now().Add(time.Hour))
	before := len(snd.sent)
	must(t, svc.DeliverAll(ctx))
	if pushState(t, e, users["dev:alice"], "vid00000003") != "pending" {
		t.Fatal("cap exceeded")
	}
	if len(snd.sent) != before+1 { // bob (unmuted) still has room
		t.Fatalf("bob's push missing: %d -> %d", before, len(snd.sent))
	}
	// Next local day it goes out (still under 24h old).
	clk.set(time.Date(2026, 12, 20, 1, 0, 0, 0, time.UTC))
	must(t, svc.DeliverAll(ctx))
	if got := pushState(t, e, users["dev:alice"], "vid00000003"); got != "sent" {
		t.Fatalf("next day: %s", got)
	}

	// Transient FCM failure: stays pending for the next run.
	_, err = e.st.Pool.Exec(ctx, `UPDATE notifications SET push_state = 'pending' WHERE user_id = $1 AND video_id = 'vid00000003'`, users["dev:alice"])
	must(t, err)
	_, err = e.st.Pool.Exec(ctx, `DELETE FROM push_sends WHERE user_id = $1`, users["dev:alice"])
	must(t, err)
	snd.fail = true
	must(t, svc.DeliverAll(ctx))
	if got := pushState(t, e, users["dev:alice"], "vid00000003"); got != "pending" {
		t.Fatalf("transient failure: %s", got)
	}

	// The token moves when another account registers it on the same phone; DELETE drops it.
	if code := e.doDevice("PUT", "/v1/me/push-token", "dev:dave", "phone2", map[string]any{"token": tok(1)}, nil); code != 204 {
		t.Fatalf("move token: %d", code)
	}
	var owner string
	must(t, e.st.Pool.QueryRow(ctx, `SELECT u.firebase_uid FROM user_devices d JOIN users u ON u.id = d.user_id WHERE d.push_token = $1`, tok(1)).Scan(&owner))
	if owner != "dev:dave" {
		t.Fatalf("token owner = %s", owner)
	}
	if code := e.doDevice("DELETE", "/v1/me/push-token", "dev:dave", "phone2", nil, nil); code != 204 {
		t.Fatalf("delete token: %d", code)
	}
	must(t, e.st.Pool.QueryRow(ctx, `SELECT count(*) FROM user_devices WHERE push_token = $1`, tok(1)).Scan(&dead))
	if dead != 0 {
		t.Fatal("token not deleted")
	}
}

func TestDeliverySummaryAcrossChannels(t *testing.T) {
	e := setup(t)
	day := time.Date(2026, 12, 18, 3, 0, 0, 0, time.UTC)
	clk := &clock{t: day}
	svc, _, snd := newNotify(t, e, clk)
	ctx := context.Background()
	alice := e.userID("dev:alice")
	e.doDevice("PUT", "/v1/me/push-token", "dev:alice", "phone", map[string]any{"token": "fcm-token-alice-xxxxxxxxxxxx"}, nil)
	for i := range 5 {
		ch := fmt.Sprintf("UCsumm%018d", i)
		must(t, e.st.UpsertChannel(ctx, store.Channel{ID: ch, Title: fmt.Sprintf("Channel %d", i)}))
		e.do("PUT", "/v1/channels/"+ch+"/follow", "dev:alice", nil, nil)
		for j := range 2 {
			id := fmt.Sprintf("summ%d%06d", i, j)
			addVideo(t, e.st, testVideo{id: id, channel: ch, title: "Video " + id, level: 5, published: time.Now().Add(-time.Hour)})
			clk.set(day.Add(time.Duration(i*2+j) * time.Minute))
			if n, err := svc.FanOut(ctx, id); err != nil || n != 1 {
				t.Fatalf("fan-out %s: %d %v", id, n, err)
			}
		}
	}
	clk.set(day.Add(30 * time.Minute))
	must(t, svc.DeliverAll(ctx))
	if len(snd.sent) != 3 {
		t.Fatalf("10 videos from 5 channels must be 3 pushes (cap), got %d", len(snd.sent))
	}
	if !strings.HasSuffix(snd.sent[0].msg.Title, "posted 2 new videos") || snd.sent[2].msg.Data["route"] != "/notifications" {
		t.Fatalf("pushes = %+v", snd.sent)
	}
	var sent, pending int
	must(t, e.st.Pool.QueryRow(ctx, `SELECT count(*) FILTER (WHERE push_state = 'sent'), count(*) FILTER (WHERE push_state = 'pending')
		FROM notifications WHERE user_id = $1`, alice).Scan(&sent, &pending))
	if sent != 10 || pending != 0 {
		t.Fatalf("sent=%d pending=%d", sent, pending)
	}
}

// The sweep fans out ready videos the pipeline hook missed, once.
func TestNotifySweep(t *testing.T) {
	e := setup(t)
	clk := &clock{t: time.Now().UTC()}
	svc, _, _ := newNotify(t, e, clk)
	ctx := context.Background()
	e.do("PUT", "/v1/channels/"+testChannel+"/follow", "dev:alice", nil, nil)
	// The seed's other videos are old uploads (backfill): they must not notify.
	_, err := e.st.Pool.Exec(ctx, `UPDATE videos SET published_at = '2020-01-01' WHERE id <> 'vid00000003'`)
	must(t, err)
	markFresh(t, e, "vid00000003")
	must(t, svc.Sweep(ctx))
	must(t, svc.Sweep(ctx))
	var n, fanouts int
	must(t, e.st.Pool.QueryRow(ctx, `SELECT count(*) FROM notifications`).Scan(&n))
	must(t, e.st.Pool.QueryRow(ctx, `SELECT count(*) FROM video_fanouts`).Scan(&fanouts))
	if n != 1 || fanouts != 1 {
		t.Fatalf("notifications=%d fanouts=%d", n, fanouts)
	}
	tasks := pendingTasks(t, "low")
	if len(tasks) != 1 || tasks[0].Type != notify.TaskDeliver {
		// ProcessIn puts the delivery in the scheduled set, not pending.
		ropt, _ := asynq.ParseRedisURI(os.Getenv("TEST_REDIS_URL"))
		in := asynq.NewInspector(ropt)
		defer in.Close()
		sched, _ := in.ListScheduledTasks("low")
		if len(sched) != 1 || sched[0].Type != notify.TaskDeliver {
			t.Fatalf("delivery not scheduled: pending=%v scheduled=%v", tasks, sched)
		}
	}
	// Old notifications are pruned.
	_, err = e.st.Pool.Exec(ctx, `UPDATE notifications SET created_at = now() - interval '100 days'`)
	must(t, err)
	must(t, svc.Sweep(ctx))
	must(t, e.st.Pool.QueryRow(ctx, `SELECT count(*) FROM notifications`).Scan(&n))
	if n != 0 {
		t.Fatal("old notifications kept")
	}
}

func TestChannelPage(t *testing.T) {
	e := setup(t)
	const alice = "dev:alice"
	var ch store.ChannelSummary
	if code := e.do("GET", "/v1/channels/"+testChannel, alice, nil, &ch); code != 200 || ch.VideoCount != 3 || ch.Following || ch.Title != "Test Channel" {
		t.Fatalf("channel: %d %+v", code, ch)
	}
	if code := e.do("GET", "/v1/channels/UCnope00000000000000000a", alice, nil, nil); code != 404 {
		t.Fatalf("unknown channel: %d", code)
	}
	if code := e.do("GET", "/v1/channels/bad", alice, nil, nil); code != 400 {
		t.Fatalf("bad id: %d", code)
	}
	for i := range 25 {
		addVideo(t, e.st, testVideo{id: fmt.Sprintf("chpage%05d", i), channel: testChannel, title: "More", level: float32(1 + i%9),
			published: time.Now().Add(-time.Duration(i+5) * time.Hour)})
	}
	type page struct {
		Items []struct {
			ID    string  `json:"id"`
			Level float64 `json:"level"`
		} `json:"items"`
		NextCursor string `json:"next_cursor"`
	}
	for _, sort := range []string{"latest", "easiest"} {
		var all []string
		levels := []float64{}
		cursor := ""
		for {
			var p page
			path := "/v1/channels/" + testChannel + "/videos?sort=" + sort
			if cursor != "" {
				path += "&cursor=" + url.QueryEscape(cursor)
			}
			if code := e.do("GET", path, alice, nil, &p); code != 200 {
				t.Fatalf("%s: %d", sort, code)
			}
			for _, it := range p.Items {
				all = append(all, it.ID)
				levels = append(levels, it.Level)
			}
			if p.NextCursor == "" {
				break
			}
			cursor = p.NextCursor
		}
		if len(all) != 28 {
			t.Fatalf("%s: %d videos", sort, len(all))
		}
		seen := map[string]bool{}
		for _, id := range all {
			if seen[id] {
				t.Fatalf("%s: duplicate %s", sort, id)
			}
			seen[id] = true
		}
		if sort == "latest" && all[0] != "vid00000001" {
			t.Fatalf("latest first: %v", all[:3])
		}
		if sort == "easiest" {
			for i := 1; i < len(levels); i++ {
				if levels[i] < levels[i-1] {
					t.Fatalf("easiest not ascending: %v", levels)
				}
			}
		}
	}
	if code := e.do("GET", "/v1/channels/"+testChannel+"/videos?sort=nope", alice, nil, nil); code != 400 {
		t.Fatalf("bad sort: %d", code)
	}
	if code := e.do("GET", "/v1/channels/"+testChannel+"/videos?cursor=junk", alice, nil, nil); code != 400 {
		t.Fatalf("bad cursor: %d", code)
	}
}

// A guest's follows (with mute), inbox and push settings survive sign-in.
func TestMergeKeepsNotifications(t *testing.T) {
	e := setup(t)
	clk := &clock{t: time.Now().UTC()}
	svc, _, _ := newNotify(t, e, clk)
	ctx := context.Background()
	const guest = "dev:anon-9"
	e.do("PUT", "/v1/channels/"+testChannel+"/follow", guest, nil, nil)
	e.do("PUT", "/v1/channels/"+testChannel+"/mute", guest, nil, nil)
	e.do("PATCH", "/v1/me/notification-settings", guest, map[string]any{"active_start_min": 600}, nil)
	markFresh(t, e, "vid00000001")
	if _, err := svc.FanOut(ctx, "vid00000001"); err != nil {
		t.Fatal(err)
	}
	if code := e.do("POST", "/v1/me/merge", "dev:carl", map[string]any{"guest_token": guest}, nil); code != 204 {
		t.Fatalf("merge: %d", code)
	}
	var following struct {
		Items []struct {
			Muted bool `json:"muted"`
		} `json:"items"`
	}
	var inbox struct {
		Items []any `json:"items"`
	}
	var prefs store.NotificationPrefs
	e.do("GET", "/v1/me/following", "dev:carl", nil, &following)
	e.do("GET", "/v1/notifications", "dev:carl", nil, &inbox)
	e.do("GET", "/v1/me/notification-settings", "dev:carl", nil, &prefs)
	if len(following.Items) != 1 || !following.Items[0].Muted || len(inbox.Items) != 1 || prefs.ActiveStartMin != 600 {
		t.Fatalf("after merge: following=%+v inbox=%d prefs=%+v", following, len(inbox.Items), prefs)
	}
}
