package notify

import (
	"context"
	"crypto/hmac"
	"crypto/sha512"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"hash"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"google.golang.org/api/option"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// fakeFCM plays the FCM v1 send endpoint: tokens starting with "dead" are unregistered,
// "bad" ones are refused as invalid arguments, the rest are accepted.
type fakeFCM struct {
	mu   sync.Mutex
	msgs []map[string]any
}

func (f *fakeFCM) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Message map[string]any `json:"message"`
	}
	_ = json.NewDecoder(r.Body).Decode(&body)
	f.mu.Lock()
	f.msgs = append(f.msgs, body.Message)
	f.mu.Unlock()
	tok, _ := body.Message["token"].(string)
	switch {
	case strings.HasPrefix(tok, "dead"):
		w.WriteHeader(http.StatusNotFound)
		io.WriteString(w, `{"error":{"code":404,"message":"not found","status":"NOT_FOUND","details":[`+
			`{"@type":"type.googleapis.com/google.firebase.fcm.v1.FcmError","errorCode":"UNREGISTERED"}]}}`)
	case strings.HasPrefix(tok, "bad"):
		w.WriteHeader(http.StatusBadRequest)
		io.WriteString(w, `{"error":{"code":400,"message":"bad","status":"INVALID_ARGUMENT"}}`)
	default:
		io.WriteString(w, `{"name":"projects/p/messages/1"}`)
	}
}

func newFakeFCM(t *testing.T) (*FCM, *fakeFCM) {
	f := &fakeFCM{}
	srv := httptest.NewServer(f)
	t.Cleanup(srv.Close)
	s, err := NewFCM(context.Background(), "p", option.WithEndpoint(srv.URL), option.WithoutAuthentication())
	if err != nil {
		t.Fatal(err)
	}
	return s, f
}

func TestFCMSend(t *testing.T) {
	s, f := newFakeFCM(t)
	m := Message{Title: "T", Body: "B", ImageURL: "https://i.ytimg.com/x.jpg", CollapseKey: "ch_a", Data: map[string]string{"route": "/watch/x"}}
	tokens := make([]string, 0, 503)
	for i := range 501 {
		tokens = append(tokens, fmt.Sprintf("ok-%03d", i))
	}
	tokens = append(tokens, "dead-1", "bad-1")
	res, err := s.Send(context.Background(), tokens, m)
	if err != nil {
		t.Fatal(err)
	}
	if len(res) != len(tokens) || len(f.msgs) != len(tokens) {
		t.Fatalf("results %d, requests %d", len(res), len(f.msgs))
	}
	for i, r := range res {
		if r.Token != tokens[i] {
			t.Fatalf("result %d is for %s", i, r.Token)
		}
	}
	if r := res[0]; r.Err != nil || r.Invalid {
		t.Fatalf("ok token: %+v", r)
	}
	if r := res[501]; r.Err == nil || !r.Invalid {
		t.Fatalf("unregistered token: %+v", r)
	}
	if r := res[502]; r.Err == nil || r.Invalid {
		t.Fatalf("refused token: %+v", r)
	}
	msg := f.msgs[0]
	android, _ := msg["android"].(map[string]any)
	apns, _ := msg["apns"].(map[string]any)
	if msg["notification"].(map[string]any)["title"] != "T" || android["collapse_key"] != "ch_a" ||
		apns["headers"].(map[string]any)["apns-collapse-id"] != "ch_a" || msg["data"].(map[string]any)["route"] != "/watch/x" {
		t.Fatalf("message: %v", msg)
	}
	// A message FCM's client refuses before sending.
	if _, err := s.Send(context.Background(), []string{"ok-1"}, Message{ImageURL: "not a url"}); err == nil {
		t.Fatal("invalid message sent")
	}
}

func TestNewFCMNeedsProject(t *testing.T) {
	t.Setenv("GOOGLE_CLOUD_PROJECT", "")
	t.Setenv("GCLOUD_PROJECT", "")
	t.Setenv("GOOGLE_APPLICATION_CREDENTIALS", "")
	if _, err := NewFCM(context.Background(), "", option.WithoutAuthentication()); err == nil || !strings.Contains(err.Error(), "firebase messaging") {
		t.Fatalf("no project: %v", err)
	}
}

func TestLogSender(t *testing.T) {
	var b strings.Builder
	res, err := LogSender{Log: slog.New(slog.NewTextHandler(&b, nil))}.Send(context.Background(), []string{"a", "b"},
		Message{Title: "T", Data: map[string]string{"route": "/r"}})
	if err != nil || len(res) != 2 || res[1].Token != "b" || res[1].Err != nil || !strings.Contains(b.String(), "route=/r") {
		t.Fatalf("%v %v %q", res, err, b.String())
	}
}

func TestPlanDefaultsLanguageToVietnamese(t *testing.T) {
	c := pc(pending(1, "a", time.Hour))
	c.NativeLang = ""
	if p := PlanDelivery(DefaultConfig(), c, 0, now).Pushes[0]; !strings.HasSuffix(p.Body, "EN + VI subtitles ready") {
		t.Fatalf("body %q", p.Body)
	}
	c.NativeLang = "ja"
	if p := PlanDelivery(DefaultConfig(), c, 0, now).Pushes[0]; !strings.HasSuffix(p.Body, "EN + JA subtitles ready") {
		t.Fatalf("body %q", p.Body)
	}
}

func TestSummaryOfTwoChannels(t *testing.T) {
	items := []store.PendingPush{pending(1, "a", 2*time.Hour), pending(2, "b", time.Hour)}
	plan := PlanDelivery(DefaultConfig(), pc(items...), 2, now)
	if len(plan.Pushes) != 1 || plan.Pushes[0].Body != "Channel b and Channel a posted new videos · EN + VI subtitles ready" {
		t.Fatalf("plan %+v", plan.Pushes)
	}
}

// Pending notifications out of order: a channel whose first-listed item is recent is
// not ready, but its oldest item's window has already ended: plan again right away.
func TestNextDeliveryWindowAlreadyOver(t *testing.T) {
	cfg := DefaultConfig()
	c := pc(pending(1, "a", time.Minute), pending(2, "a", time.Hour))
	plan := PlanDelivery(cfg, c, 0, now)
	if len(plan.Pushes) != 0 {
		t.Fatalf("pushes %+v", plan.Pushes)
	}
	if got := NextDelivery(cfg, c, plan, 0, now); got == nil || !got.Equal(now) {
		t.Fatalf("next = %v, want now", got)
	}
}

func TestVerifySignatureSHA384And512(t *testing.T) {
	body := []byte("payload")
	for algo, h := range map[string]func() hash.Hash{"sha384": sha512.New384, "sha512": sha512.New} {
		m := hmac.New(h, []byte("s"))
		m.Write(body)
		sig := algo + "=" + hex.EncodeToString(m.Sum(nil))
		if !VerifySignature("s", sig, body) {
			t.Errorf("%s rejected", algo)
		}
		if VerifySignature("s", sig, []byte("other")) {
			t.Errorf("%s accepted a tampered body", algo)
		}
	}
}

func TestParseFeedEntryInheritsChannel(t *testing.T) {
	f, err := ParseFeed(strings.NewReader(`<feed xmlns:yt="http://www.youtube.com/xml/schemas/2015" xmlns="http://www.w3.org/2005/Atom">` +
		`<yt:channelId>UCtest00000000000000000a</yt:channelId><entry><yt:videoId>newvideo001</yt:videoId></entry></feed>`))
	if err != nil || len(f.Entries) != 1 || f.Entries[0].ChannelID != "UCtest00000000000000000a" {
		t.Fatalf("%+v %v", f, err)
	}
}

func TestServiceDefaults(t *testing.T) {
	s := &Service{}
	if d := time.Since(s.now()); d < 0 || d > time.Minute || s.now().Location() != time.UTC {
		t.Fatalf("now: %v", s.now())
	}
	if c := s.http(); c.Timeout != 20*time.Second {
		t.Fatalf("default client: %v", c.Timeout)
	}
	hc := &http.Client{}
	s.HTTP = hc
	if s.http() != hc {
		t.Fatal("configured client not used")
	}
	if s.verifyWindow() != time.Hour {
		t.Fatalf("default verify window: %v", s.verifyWindow())
	}
	s.Cfg.VerifyWindow = time.Minute
	if s.verifyWindow() != time.Minute {
		t.Fatal("configured verify window not used")
	}
}
