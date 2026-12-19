package httpapi

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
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

	"github.com/solotubeapp/solo-tube/backend/internal/notify"
)

// scriptedSender answers every token with ok, an invalid token or a transient error,
// or fails the whole send; before runs first.
type scriptedSender struct {
	mu      sync.Mutex
	invalid bool  // every token is unregistered
	err     error // the send itself fails
	before  func()
	calls   int
}

func (s *scriptedSender) Send(_ context.Context, tokens []string, _ notify.Message) ([]notify.Result, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.calls++
	if s.before != nil {
		s.before()
	}
	if s.err != nil {
		return nil, s.err
	}
	out := make([]notify.Result, len(tokens))
	for i, t := range tokens {
		out[i] = notify.Result{Token: t}
		if s.invalid {
			out[i].Err, out[i].Invalid = errors.New("unregistered"), true
		}
	}
	return out, nil
}

// duePush gives dev:alice (one device) a pending push of vid00000001 that is due now.
func duePush(t *testing.T, e *env) (*notify.Service, *clock, uuid.UUID) {
	t.Helper()
	day := time.Date(2026, 12, 18, 3, 0, 0, 0, time.UTC) // 10:00 in Vietnam
	clk := &clock{t: day}
	svc, _, _ := newNotify(t, e, clk)
	user := e.userID("dev:alice")
	e.do("PUT", "/v1/channels/"+testChannel+"/follow", "dev:alice", nil, nil)
	if code := e.doDevice("PUT", "/v1/me/push-token", "dev:alice", "phone", map[string]any{"token": "fcm-token-alice-xxxxxxxxxxxxxxxx", "platform": "ios"}, nil); code != 204 {
		t.Fatalf("push token: %d", code)
	}
	markFresh(t, e, "vid00000001")
	if n, err := svc.FanOut(context.Background(), "vid00000001"); err != nil || n != 1 {
		t.Fatalf("fan-out: %d %v", n, err)
	}
	clk.set(day.Add(11 * time.Minute))
	return svc, clk, user
}

func TestDeliverFailures(t *testing.T) {
	ctx := context.Background()
	for _, c := range []struct {
		name  string
		setup func(e *env, svc *notify.Service, clk *clock) // returns nothing; injects the fault
		want  string
	}{
		{"push context", func(e *env, _ *notify.Service, _ *clock) { e.failQuery("users", "%LEFT JOIN notification_prefs%") }, "injected failure"},
		{"pushes today", func(e *env, _ *notify.Service, _ *clock) { e.failQuery("push_sends", "%") }, "injected failure"},
		{"settle expired", func(e *env, _ *notify.Service, clk *clock) {
			clk.set(clk.now().Add(25 * time.Hour))
			e.failWrites("notifications", "UPDATE")
		}, "injected failure"},
		{"send", func(_ *env, svc *notify.Service, _ *clock) { svc.Sender = &scriptedSender{err: errors.New("fcm down")} }, "send push: fcm down"},
		{"clear dead tokens", func(e *env, svc *notify.Service, _ *clock) {
			svc.Sender = &scriptedSender{invalid: true}
			e.failWrites("user_devices", "UPDATE")
		}, "injected failure"},
		{"record push", func(e *env, svc *notify.Service, _ *clock) {
			svc.Sender = &scriptedSender{}
			e.failWrites("push_sends", "INSERT")
		}, "injected failure"},
		{"schedule seq", func(e *env, _ *notify.Service, _ *clock) { e.failQuery("push_schedule", "%SELECT seq%") }, "injected failure"},
	} {
		t.Run(c.name, func(t *testing.T) {
			e := setup(t)
			svc, clk, user := duePush(t, e)
			c.setup(e, svc, clk)
			if err := svc.DeliverUser(ctx, user); err == nil || !strings.Contains(err.Error(), c.want) {
				t.Fatalf("got %v, want %q", err, c.want)
			}
			if got := pushState(t, e, user, "vid00000001"); got != "pending" && c.name != "settle expired" {
				t.Fatalf("push state %s after a failure", got)
			}
		})
	}
}

func TestDeliverDeadAndUnconfigured(t *testing.T) {
	ctx := context.Background()
	// Every token is dead: the push settles as no_device and the token is cleared.
	e := setup(t)
	svc, _, user := duePush(t, e)
	svc.Sender = &scriptedSender{invalid: true}
	must(t, svc.DeliverUser(ctx, user))
	if got := pushState(t, e, user, "vid00000001"); got != "no_device" {
		t.Fatalf("all dead: %s", got)
	}
	// Push not configured: notifications stay in the inbox only.
	e = setup(t)
	svc, _, user = duePush(t, e)
	svc.Sender = nil
	must(t, svc.DeliverUser(ctx, user))
	if got := pushState(t, e, user, "vid00000001"); got != "no_device" {
		t.Fatalf("no sender: %s", got)
	}
}

func TestDeliverAllFailures(t *testing.T) {
	ctx := context.Background()
	e := setup(t)
	svc, _, user := duePush(t, e)
	// One user's failure is logged, not fatal.
	restore := e.failQuery("users", "%LEFT JOIN notification_prefs%")
	must(t, svc.DeliverAll(ctx))
	restore()
	if got := pushState(t, e, user, "vid00000001"); got != "pending" {
		t.Fatalf("state %s", got)
	}
	// The due list cannot be read.
	restore = e.failQuery("push_schedule", "%next_push_at <=%")
	if err := svc.DeliverAll(ctx); err == nil {
		t.Fatal("no error without the schedule")
	}
	restore()
	// Cancelled while sending: the run stops with the context's error.
	cctx, cancel := context.WithCancel(ctx)
	defer cancel()
	svc.Sender = &scriptedSender{before: cancel}
	if err := svc.DeliverAll(cctx); !errors.Is(err, context.Canceled) {
		t.Fatalf("cancelled: %v", err)
	}
}

// More due users than one page: every page is read.
func TestDeliverAllPages(t *testing.T) {
	e := setup(t)
	clk := &clock{t: time.Now().UTC()}
	svc, _, _ := newNotify(t, e, clk)
	e.exec(`INSERT INTO users (id, firebase_uid) SELECT gen_random_uuid(), 'bulk' || g FROM generate_series(1, 501) g`)
	e.exec(`INSERT INTO push_schedule (user_id, next_push_at) SELECT id, now() - interval '1 hour' FROM users WHERE firebase_uid LIKE 'bulk%'`)
	must(t, svc.DeliverAll(context.Background()))
	var left int
	must(t, e.st.Pool.QueryRow(context.Background(), `SELECT count(*) FROM push_schedule WHERE next_push_at IS NOT NULL`).Scan(&left))
	if left != 0 {
		t.Fatalf("%d users still due", left)
	}
}

func TestSweepFailures(t *testing.T) {
	ctx := context.Background()
	prep := func(t *testing.T) (*env, *notify.Service) {
		e := setup(t)
		svc, _, _ := newNotify(t, e, &clock{t: time.Now().UTC()})
		e.do("PUT", "/v1/channels/"+testChannel+"/follow", "dev:alice", nil, nil)
		e.exec(`UPDATE videos SET published_at = '2020-01-01' WHERE id <> 'vid00000003'`)
		markFresh(t, e, "vid00000003")
		return e, svc
	}
	e, svc := prep(t)
	e.failQuery("video_fanouts", "%")
	if err := svc.Sweep(ctx); err == nil {
		t.Fatal("fresh videos unreadable: no error")
	}
	e, svc = prep(t)
	e.failWrites("notifications", "INSERT")
	if err := svc.Sweep(ctx); err == nil {
		t.Fatal("fan-out failure: no error")
	}
	e, svc = prep(t)
	e.failQuery("notifications", "%DELETE FROM notifications%")
	if err := svc.Sweep(ctx); err == nil {
		t.Fatal("prune failure: no error")
	}
	// The delivery run cannot be queued: logged, the sweep still succeeds.
	e, svc = prep(t)
	must(t, svc.Queue.Close())
	must(t, svc.Sweep(ctx))
	var n int
	must(t, e.st.Pool.QueryRow(ctx, `SELECT count(*) FROM notifications`).Scan(&n))
	if n != 1 {
		t.Fatalf("notifications %d", n)
	}
}

type failingIngester struct{ calls int }

func (f *failingIngester) IngestVideos(context.Context, string, []string) (int, error) {
	f.calls++
	return 0, errors.New("youtube down")
}

func TestNotifyTaskHandlers(t *testing.T) {
	e := setup(t)
	clk := &clock{t: time.Now().UTC()}
	svc, ing, _ := newNotify(t, e, clk)
	svc.Cfg.CallbackURL = ""
	ctx := context.Background()
	mux := asynq.NewServeMux()
	svc.Register(mux)
	task := func(typ string, payload any) error {
		var b []byte
		switch p := payload.(type) {
		case string:
			b = []byte(p)
		case nil:
		default:
			b, _ = json.Marshal(p)
		}
		return mux.ProcessTask(ctx, asynq.NewTask(typ, b))
	}
	for _, typ := range []string{notify.TaskDeliver, notify.TaskSweep, notify.TaskWebSub, notify.TaskPollRSS} {
		if err := task(typ, nil); err != nil {
			t.Fatalf("%s: %v", typ, err)
		}
	}
	for _, typ := range []string{notify.TaskIngest, notify.TaskFanOut} {
		if err := task(typ, "{"); !errors.Is(err, asynq.SkipRetry) {
			t.Fatalf("%s with a bad payload: %v", typ, err)
		}
	}
	must(t, task(notify.TaskIngest, map[string]any{"channel_id": testChannel, "video_ids": []string{"abcdefghijk"}}))
	if fmt.Sprint(ing.calls[testChannel]) != "[abcdefghijk]" {
		t.Fatalf("ingested %v", ing.calls)
	}
	// Fan-out of a video nobody follows: nothing queued; with a follower: delivery queued.
	must(t, task(notify.TaskFanOut, map[string]any{"video_id": "vid00000001"}))
	e.do("PUT", "/v1/channels/"+testChannel+"/follow", "dev:alice", nil, nil)
	markFresh(t, e, "vid00000001")
	must(t, task(notify.TaskFanOut, map[string]any{"video_id": "vid00000001"}))
	// A second delivery run inside the uniqueness window is dropped, not an error.
	must(t, svc.EnqueueDeliver(ctx, time.Minute))
	ropt, err := asynq.ParseRedisURI(os.Getenv("TEST_REDIS_URL"))
	must(t, err)
	in := asynq.NewInspector(ropt)
	defer in.Close()
	if sched, _ := in.ListScheduledTasks("low"); len(sched) != 1 || sched[0].Type != notify.TaskDeliver {
		t.Fatalf("scheduled %v", sched)
	}
}

func TestRSSFailures(t *testing.T) {
	ctx := context.Background()
	prep := func(t *testing.T) (*env, *notify.Service) {
		e := setup(t)
		clk := &clock{t: time.Now().UTC().Add(time.Minute)}
		svc, _, _ := newNotify(t, e, clk)
		svc.Cfg.CallbackURL = ""
		e.do("PUT", "/v1/channels/"+testChannel+"/follow", "dev:alice", nil, nil)
		return e, svc
	}
	failures := func(e *env) (n int) {
		must(t, e.st.Pool.QueryRow(ctx, `SELECT rss_failures FROM channel_feeds WHERE channel_id = $1`, testChannel).Scan(&n))
		return n
	}
	e, svc := prep(t)
	e.failQuery("follows", "%INSERT INTO channel_feeds%")
	if err := svc.PollDue(ctx); err == nil {
		t.Fatal("sync failure: no error")
	}
	e, svc = prep(t)
	e.failQuery("channel_feeds", "%rss_next_poll_at <=%")
	if err := svc.PollDue(ctx); err == nil {
		t.Fatal("due list failure: no error")
	}
	// Transport problems only back the channel off.
	for name, feedURL := range map[string]string{"bad URL": "http://bad host", "refused": "http://127.0.0.1:1/feed"} {
		e, svc = prep(t)
		svc.Cfg.FeedURL = feedURL
		must(t, svc.PollDue(ctx))
		if failures(e) != 1 {
			t.Fatalf("%s: failures %d", name, failures(e))
		}
	}
	// A feed that does not parse, then one whose new upload cannot be ingested.
	body := "garbage"
	feedSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("ETag", `"v2"`)
		io.WriteString(w, body)
	}))
	defer feedSrv.Close()
	e, svc = prep(t)
	svc.Cfg.FeedURL = feedSrv.URL
	must(t, svc.PollDue(ctx))
	if failures(e) != 1 {
		t.Fatalf("garbage feed: failures %d", failures(e))
	}
	e, svc = prep(t)
	svc.Cfg.FeedURL = feedSrv.URL
	body = feedFor(testChannel, entry("rssvideo001", testChannel, time.Now().Add(-time.Hour)))
	ing := &failingIngester{}
	svc.Ingest = ing
	must(t, svc.PollDue(ctx))
	var etag string
	must(t, e.st.Pool.QueryRow(ctx, `SELECT rss_etag FROM channel_feeds WHERE channel_id = $1`, testChannel).Scan(&etag))
	if ing.calls != 1 || failures(e) != 1 || etag != "" {
		t.Fatalf("ingest failure: calls %d failures %d etag %q (the old validators must stay)", ing.calls, failures(e), etag)
	}
}

func TestWebSubFailures(t *testing.T) {
	ctx := context.Background()
	hubStatus := http.StatusAccepted
	hub := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(hubStatus)
		io.WriteString(w, " hub says no ")
	}))
	defer hub.Close()
	prep := func(t *testing.T) (*env, *notify.Service, *clock) {
		e := setup(t)
		clk := &clock{t: time.Now().UTC().Truncate(time.Second)}
		svc, _, _ := newNotify(t, e, clk)
		svc.Cfg.HubURL = hub.URL
		e.do("PUT", "/v1/channels/"+testChannel+"/follow", "dev:alice", nil, nil)
		return e, svc, clk
	}
	verify := func(svc *notify.Service, mode, challenge string) url.Values {
		return url.Values{"channel_id": {testChannel}, "token": {notify.CallbackToken(svc.Cfg.Secret, testChannel)},
			"hub.mode": {mode}, "hub.topic": {notify.TopicURL(testChannel)}, "hub.challenge": {challenge}}
	}

	// Subscribe: bad hub URL, hub down, hub refuses.
	e, svc, clk := prep(t)
	svc.Cfg.HubURL = "http://bad host"
	if err := svc.Subscribe(ctx, testChannel, clk.now()); err == nil {
		t.Fatal("bad hub URL: no error")
	}
	svc.Cfg.HubURL = "http://127.0.0.1:1"
	if err := svc.Subscribe(ctx, testChannel, clk.now()); err == nil || !strings.Contains(err.Error(), "websub subscribe "+testChannel) {
		t.Fatalf("hub down: %v", err)
	}
	svc.Cfg.HubURL = hub.URL
	hubStatus = http.StatusInternalServerError
	if err := svc.Subscribe(ctx, testChannel, clk.now()); err == nil || !strings.Contains(err.Error(), "HTTP 500: hub says no") {
		t.Fatalf("hub refuses: %v", err)
	}
	// A refused subscription is logged; the request stays stamped.
	must(t, svc.RenewSubscriptions(ctx))
	var state string
	must(t, e.st.Pool.QueryRow(ctx, `SELECT websub_state FROM channel_feeds WHERE channel_id = $1`, testChannel).Scan(&state))
	if state != "requested" {
		t.Fatalf("state %s", state)
	}
	hubStatus = http.StatusAccepted

	// Renewal: off without a callback URL; database failures.
	e, svc, _ = prep(t)
	svc.Cfg.CallbackURL = ""
	must(t, svc.RenewSubscriptions(ctx))
	svc.Cfg.CallbackURL = e.srv.URL + "/webhooks/youtube/websub"
	restore := e.failQuery("follows", "%INSERT INTO channel_feeds%")
	if err := svc.RenewSubscriptions(ctx); err == nil {
		t.Fatal("sync failure: no error")
	}
	restore()
	restore = e.failQuery("channel_feeds", "%websub_lease_until IS NULL%")
	if err := svc.RenewSubscriptions(ctx); err == nil {
		t.Fatal("list failure: no error")
	}
	restore()
	restore = e.failWrites("channel_feeds", "UPDATE")
	if err := svc.RenewSubscriptions(ctx); err == nil {
		t.Fatal("stamp failure: no error")
	}
	restore()

	// Verification: malformed checks.
	e, svc, _ = prep(t)
	must(t, svc.RenewSubscriptions(ctx))
	for name, q := range map[string]url.Values{
		"bad channel id": {"channel_id": {"nope"}},
		"no challenge":   verify(svc, "subscribe", ""),
		"long challenge": verify(svc, "subscribe", strings.Repeat("x", 1025)),
		"unknown mode":   verify(svc, "bogus", "c"),
	} {
		_, code, err := svc.VerifyIntent(ctx, q)
		if err != nil || (code != 400 && code != 404) || (name == "bad channel id") != (code == 404) {
			t.Errorf("%s: %d %v", name, code, err)
		}
	}
	// Database failures while confirming or denying.
	restore = e.failWrites("channel_feeds", "UPDATE")
	if _, _, err := svc.VerifyIntent(ctx, verify(svc, "denied", "")); err == nil {
		t.Fatal("denial not recorded: no error")
	}
	if _, _, err := svc.VerifyIntent(ctx, verify(svc, "subscribe", "c")); err == nil {
		t.Fatal("confirmation not recorded: no error")
	}
	restore()
	restore = e.failQuery("follows", "%")
	if _, _, err := svc.VerifyIntent(ctx, verify(svc, "subscribe", "c")); err == nil {
		t.Fatal("follower check failed: no error")
	}
	restore()
	// The update finds nothing to confirm (a concurrent duplicate used the request up).
	e.exec(`CREATE FUNCTION test_skip_row() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RETURN NULL; END $$`)
	e.exec(`CREATE TRIGGER test_skip BEFORE UPDATE ON channel_feeds FOR EACH ROW EXECUTE FUNCTION test_skip_row()`)
	if _, code, err := svc.VerifyIntent(ctx, verify(svc, "subscribe", "c")); err != nil || code != 404 {
		t.Fatalf("used-up request: %d %v", code, err)
	}
	e.exec(`DROP TRIGGER test_skip ON channel_feeds`)
	// Unfollowed since the request: refused.
	e.do("DELETE", "/v1/channels/"+testChannel+"/follow", "dev:alice", nil, nil)
	if _, code, err := svc.VerifyIntent(ctx, verify(svc, "subscribe", "c")); err != nil || code != 404 {
		t.Fatalf("unfollowed: %d %v", code, err)
	}

	// A signed push with nothing new: acknowledged, nothing queued.
	old := feedFor(testChannel, entry("oldvideo001", testChannel, time.Now().Add(-60*24*time.Hour)))
	q := url.Values{"channel_id": {testChannel}, "token": {notify.CallbackToken(svc.Cfg.Secret, testChannel)}}
	n, err := svc.HandlePush(ctx, q, hubSign(notify.ChannelSecret(svc.Cfg.Secret, testChannel), old), []byte(old))
	if err != nil || n != 0 {
		t.Fatalf("old entry push: %d %v", n, err)
	}
}
