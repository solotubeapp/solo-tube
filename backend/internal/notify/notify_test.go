package notify

import (
	"crypto/hmac"
	"crypto/sha1" //nolint:gosec // the hub's algorithm
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"log/slog"
	"strings"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// A fixed clock: 2026-12-18 03:00 UTC = 10:00 in Vietnam (UTC+7).
var now = time.Date(2026, 12, 18, 3, 0, 0, 0, time.UTC)

const sampleFeed = `<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns:yt="http://www.youtube.com/xml/schemas/2015" xmlns:media="http://search.yahoo.com/mrss/"
      xmlns:at="http://purl.org/atompub/tombstones/1.0" xmlns="http://www.w3.org/2005/Atom">
 <link rel="self" href="http://www.youtube.com/feeds/videos.xml?channel_id=UCtest00000000000000000a"/>
 <id>yt:channel:test00000000000000000a</id>
 <yt:channelId>UCtest00000000000000000a</yt:channelId>
 <title>Test Channel</title>
 <entry>
  <id>yt:video:newvideo001</id>
  <yt:videoId>newvideo001</yt:videoId>
  <yt:channelId>UCtest00000000000000000a</yt:channelId>
  <title>A brand new video &amp; more</title>
  <link rel="alternate" href="https://www.youtube.com/watch?v=newvideo001"/>
  <published>2026-12-18T01:00:00+00:00</published>
  <updated>2026-12-18T01:05:00.123456789+00:00</updated>
 </entry>
 <entry>
  <id>yt:video:shortvideo1</id>
  <yt:videoId>shortvideo1</yt:videoId>
  <yt:channelId>UCtest00000000000000000a</yt:channelId>
  <title>A Short</title>
  <link rel="alternate" href="https://www.youtube.com/shorts/shortvideo1"/>
  <published>2026-12-17T01:00:00+00:00</published>
 </entry>
 <entry>
  <id>yt:video:oldvideo0001</id>
  <yt:videoId>oldvideo001</yt:videoId>
  <yt:channelId>UCtest00000000000000000a</yt:channelId>
  <title>Old video, edited today</title>
  <published>2025-01-01T00:00:00+00:00</published>
 </entry>
 <entry>
  <yt:videoId>bad id with spaces</yt:videoId>
  <yt:channelId>UCtest00000000000000000a</yt:channelId>
 </entry>
 <entry>
  <yt:videoId>otherchan01</yt:videoId>
  <yt:channelId>UCother0000000000000000b</yt:channelId>
  <published>2026-12-18T01:00:00+00:00</published>
 </entry>
 <at:deleted-entry ref="yt:video:gonevideo01" when="2026-12-18T00:00:00+00:00"/>
</feed>`

func TestParseFeed(t *testing.T) {
	f, err := ParseFeed(strings.NewReader(sampleFeed))
	if err != nil {
		t.Fatal(err)
	}
	if f.ChannelID != "UCtest00000000000000000a" {
		t.Fatalf("channel = %q", f.ChannelID)
	}
	if len(f.Entries) != 4 {
		t.Fatalf("entries = %+v (the malformed id must be dropped)", f.Entries)
	}
	e := f.Entries[0]
	if e.VideoID != "newvideo001" || e.Title != "A brand new video & more" || e.Short ||
		!e.Published.Equal(time.Date(2026, 12, 18, 1, 0, 0, 0, time.UTC)) || e.Updated.IsZero() {
		t.Fatalf("entry = %+v", e)
	}
	if !f.Entries[1].Short {
		t.Fatal("a /shorts/ link must mark the entry as a Short")
	}
	if len(f.Deleted) != 1 || f.Deleted[0] != "gonevideo01" {
		t.Fatalf("deleted = %v", f.Deleted)
	}
	if _, err := ParseFeed(strings.NewReader("<html>not a feed</html>")); err == nil {
		t.Fatal("non-Atom document accepted")
	}
	if _, err := ParseFeed(strings.NewReader("<feed")); err == nil {
		t.Fatal("truncated XML accepted")
	}
}

func TestNewEntriesFiltersShortsOldAndForeign(t *testing.T) {
	s := &Service{Cfg: DefaultConfig(), Now: func() time.Time { return now }}
	f, _ := ParseFeed(strings.NewReader(sampleFeed))
	got := s.newEntries(f, "UCtest00000000000000000a")
	if fmt.Sprint(got) != "[newvideo001]" {
		t.Fatalf("new entries = %v, want only the fresh long-form upload of this channel", got)
	}
}

func sign(algo, secret, body string) string {
	h := sha1.New
	if algo == "sha256" {
		h = sha256.New
	}
	m := hmac.New(h, []byte(secret))
	io.WriteString(m, body)
	return algo + "=" + hex.EncodeToString(m.Sum(nil))
}

func TestVerifySignature(t *testing.T) {
	secret := ChannelSecret([]byte("master-secret-master-secret-1234"), "UCtest00000000000000000a")
	body := sampleFeed
	if !VerifySignature(secret, sign("sha1", secret, body), []byte(body)) {
		t.Fatal("valid sha1 signature rejected")
	}
	if !VerifySignature(secret, sign("sha256", secret, body), []byte(body)) {
		t.Fatal("valid sha256 signature rejected")
	}
	bad := []string{
		"", "sha1", "sha1=", "md5=" + strings.Repeat("0", 32), "sha1=zz",
		sign("sha1", "other-secret", body), // wrong key
		strings.ToUpper(sign("sha1", secret, body+" ")),
	}
	for _, h := range bad {
		if VerifySignature(secret, h, []byte(body)) {
			t.Fatalf("signature %q accepted", h)
		}
	}
	if VerifySignature(secret, sign("sha1", secret, body), []byte(body+"tampered")) {
		t.Fatal("tampered body accepted")
	}
	// Secrets differ per channel and are stable.
	a := ChannelSecret([]byte("k"), "UCa")
	if a == ChannelSecret([]byte("k"), "UCb") || a != ChannelSecret([]byte("k"), "UCa") || len(a) != 64 {
		t.Fatal("channel secrets must be stable, distinct and 32 bytes hex")
	}
}

func prefs() store.NotificationPrefs { return store.DefaultNotificationPrefs }

func TestActiveHours(t *testing.T) {
	p := prefs() // 8:00-22:00 at UTC+7
	cases := []struct {
		utc  string
		want bool
	}{
		{"00:59", false}, // 07:59 local
		{"01:00", true},  // 08:00
		{"14:59", true},  // 21:59
		{"15:00", false}, // 22:00
		{"20:00", false}, // 03:00
	}
	for _, c := range cases {
		tm, _ := time.Parse("2006-01-02 15:04", "2026-12-18 "+c.utc)
		if got := InActiveHours(p, tm); got != c.want {
			t.Errorf("%s UTC: active=%v want %v", c.utc, got, c.want)
		}
	}
	night := store.NotificationPrefs{Enabled: true, ActiveStartMin: 20 * 60, ActiveEndMin: 2 * 60, UTCOffsetMin: 0}
	for utc, want := range map[string]bool{"19:59": false, "20:00": true, "23:30": true, "01:59": true, "02:00": false} {
		tm, _ := time.Parse("2006-01-02 15:04", "2026-12-18 "+utc)
		if got := InActiveHours(night, tm); got != want {
			t.Errorf("overnight window %s: %v want %v", utc, got, want)
		}
	}
	always := store.NotificationPrefs{ActiveStartMin: 0, ActiveEndMin: 0}
	if !InActiveHours(always, now) {
		t.Error("equal start and end means any time")
	}
}

func TestLocalDayStart(t *testing.T) {
	// 2026-12-18 20:00 UTC is already 2026-12-19 03:00 in Vietnam.
	tm := time.Date(2026, 12, 18, 20, 0, 0, 0, time.UTC)
	if got := LocalDayStart(prefs(), tm); !got.Equal(time.Date(2026, 12, 18, 17, 0, 0, 0, time.UTC)) {
		t.Fatalf("day start = %v", got)
	}
	if got := LocalDayStart(prefs(), now); !got.Equal(time.Date(2026, 12, 17, 17, 0, 0, 0, time.UTC)) {
		t.Fatalf("day start = %v", got)
	}
}

func pending(id int64, ch string, ago time.Duration) store.PendingPush {
	return store.PendingPush{ID: id, ChannelID: ch, ChannelTitle: "Channel " + ch, VideoID: fmt.Sprintf("video%06d", id),
		VideoTitle: fmt.Sprintf("Video %d", id), CreatedAt: now.Add(-ago)}
}

func pc(items ...store.PendingPush) store.PushContext {
	return store.PushContext{Prefs: prefs(), NativeLang: "vi", Tokens: []string{"tok"}, Pending: items}
}

func TestPlanCollapsesOneChannel(t *testing.T) {
	plan := PlanDelivery(DefaultConfig(), pc(pending(1, "a", 40*time.Minute), pending(2, "a", 20*time.Minute), pending(3, "a", time.Minute)), 0, now)
	if len(plan.Pushes) != 1 {
		t.Fatalf("pushes = %+v", plan.Pushes)
	}
	p := plan.Pushes[0]
	if fmt.Sprint(p.NotificationIDs) != "[1 2 3]" || p.Title != "Channel a posted 3 new videos" ||
		p.Data["route"] != "/watch/video000003" || p.CollapseKey != "ch_a" || p.Data["notification_ids"] != "1,2,3" {
		t.Fatalf("push = %+v", p)
	}
	if !strings.Contains(p.Body, "“Video 3” and 2 more") || !strings.Contains(p.Body, "EN + VI") {
		t.Fatalf("body = %q", p.Body)
	}
	single := PlanDelivery(DefaultConfig(), pc(pending(9, "b", time.Hour)), 0, now).Pushes[0]
	if single.Title != "Channel b posted a new video" || single.Body != "“Video 9” · EN + VI subtitles ready" {
		t.Fatalf("single = %+v", single)
	}
}

func TestPlanWaitsForBatchWindow(t *testing.T) {
	plan := PlanDelivery(DefaultConfig(), pc(pending(1, "a", 5*time.Minute)), 0, now)
	if len(plan.Pushes) != 0 {
		t.Fatal("a video inside the batching window must wait")
	}
	plan = PlanDelivery(DefaultConfig(), pc(pending(1, "a", 10*time.Minute)), 0, now)
	if len(plan.Pushes) != 1 {
		t.Fatal("window passed: must send")
	}
}

func TestPlanDailyCapAndSummary(t *testing.T) {
	items := []store.PendingPush{
		pending(1, "a", 5*time.Hour), pending(2, "b", 4*time.Hour), pending(3, "c", 3*time.Hour),
		pending(4, "d", 2*time.Hour), pending(5, "e", time.Hour),
	}
	plan := PlanDelivery(DefaultConfig(), pc(items...), 0, now)
	if len(plan.Pushes) != 3 {
		t.Fatalf("5 channels, cap 3: pushes = %d", len(plan.Pushes))
	}
	// Newest channels first; the overflow shares the last push.
	if plan.Pushes[0].Data["channel_id"] != "e" || plan.Pushes[1].Data["channel_id"] != "d" {
		t.Fatalf("order = %+v", plan.Pushes)
	}
	sum := plan.Pushes[2]
	if fmt.Sprint(sum.NotificationIDs) != "[3 2 1]" || sum.Data["route"] != "/notifications" ||
		sum.Body != "Channel c, Channel b and 1 more posted new videos · EN + VI subtitles ready" {
		t.Fatalf("summary = %+v", sum)
	}
	// Two sent today: one left, everything goes into one summary.
	plan = PlanDelivery(DefaultConfig(), pc(items...), 2, now)
	if len(plan.Pushes) != 1 || len(plan.Pushes[0].NotificationIDs) != 5 {
		t.Fatalf("one push left: %+v", plan.Pushes)
	}
	// Cap reached: nothing is sent and nothing is dropped (stays pending for tomorrow).
	plan = PlanDelivery(DefaultConfig(), pc(items...), 3, now)
	if len(plan.Pushes) != 0 || len(plan.Expired)+len(plan.Off)+len(plan.Muted)+len(plan.NoDevice) != 0 {
		t.Fatalf("capped: %+v", plan)
	}
}

func TestPlanQuietHoursMuteOffExpiredNoDevice(t *testing.T) {
	cfg := DefaultConfig()
	night := time.Date(2026, 12, 18, 16, 0, 0, 0, time.UTC) // 23:00 in Vietnam
	items := []store.PendingPush{pending(1, "a", time.Hour)}
	if plan := PlanDelivery(cfg, pc(items...), 0, night); len(plan.Pushes) != 0 || len(plan.Expired) != 0 {
		t.Fatalf("quiet hours must queue, not send or drop: %+v", plan)
	}
	muted := pending(2, "b", time.Hour)
	muted.Muted = true
	old := pending(3, "c", 25*time.Hour)
	plan := PlanDelivery(cfg, pc(pending(1, "a", time.Hour), muted, old), 0, now)
	if fmt.Sprint(plan.Muted) != "[2]" || fmt.Sprint(plan.Expired) != "[3]" || len(plan.Pushes) != 1 {
		t.Fatalf("plan = %+v", plan)
	}
	off := pc(pending(1, "a", time.Hour))
	off.Prefs.Enabled = false
	if plan := PlanDelivery(cfg, off, 0, now); fmt.Sprint(plan.Off) != "[1]" || len(plan.Pushes) != 0 {
		t.Fatalf("off = %+v", plan)
	}
	none := pc(pending(1, "a", time.Hour))
	none.Tokens = nil
	if plan := PlanDelivery(cfg, none, 0, now); fmt.Sprint(plan.NoDevice) != "[1]" {
		t.Fatalf("no device = %+v", plan)
	}
}

func TestNextPollStaggersAndBacksOff(t *testing.T) {
	s := &Service{Cfg: DefaultConfig(), Log: slog.New(slog.DiscardHandler)}
	s.Cfg.CallbackURL, s.Cfg.Secret = "https://api.example.com/webhooks/youtube/websub", []byte("x")
	lease := now.Add(48 * time.Hour)
	a := s.nextPoll(store.ChannelFeed{ChannelID: "UCa"}, now, 0)
	b := s.nextPoll(store.ChannelFeed{ChannelID: "UCb"}, now, 0)
	if a.Equal(b) {
		t.Fatal("channels must be staggered")
	}
	if d := a.Sub(now); d < 30*time.Minute || d > 36*time.Minute {
		t.Fatalf("no websub: next in %v", d)
	}
	if d := s.nextPoll(store.ChannelFeed{ChannelID: "UCa", WebSubState: "active", WebSubLeaseTill: &lease}, now, 0).Sub(now); d < 6*time.Hour {
		t.Fatalf("active websub: poll rarely, got %v", d)
	}
	if d := s.nextPoll(store.ChannelFeed{ChannelID: "UCa"}, now, 3).Sub(now); d < 4*time.Hour {
		t.Fatalf("3 failures: back off, got %v", d)
	}
	if d := s.nextPoll(store.ChannelFeed{ChannelID: "UCa"}, now, 50).Sub(now); d > 15*time.Hour {
		t.Fatalf("backoff must be capped, got %v", d)
	}
}

func TestNextActive(t *testing.T) {
	p := prefs() // 8:00-22:00 at UTC+7
	at := func(s string) time.Time {
		tm, err := time.Parse("2006-01-02 15:04", s)
		if err != nil {
			t.Fatal(err)
		}
		return tm
	}
	cases := map[string]string{
		"2026-12-18 03:00": "2026-12-18 03:00", // 10:00 local: now
		"2026-12-18 00:30": "2026-12-18 01:00", // 07:30 local: 08:00 today
		"2026-12-18 15:00": "2026-12-19 01:00", // 22:00 local: 08:00 tomorrow
		"2026-12-18 16:59": "2026-12-19 01:00", // 23:59 local
		"2026-12-18 17:00": "2026-12-19 01:00", // 00:00 local (new day)
		"2026-12-31 20:00": "2027-01-01 01:00", // year end
	}
	for in, want := range cases {
		if got := NextActive(p, at(in)); !got.Equal(at(want)) {
			t.Errorf("NextActive(%s UTC) = %v, want %s", in, got, want)
		}
	}
	night := store.NotificationPrefs{Enabled: true, ActiveStartMin: 20 * 60, ActiveEndMin: 2 * 60, UTCOffsetMin: -300} // UTC-5
	if got := NextActive(night, at("2026-12-18 12:00")); !got.Equal(at("2026-12-19 01:00")) {                          // 07:00 local -> 20:00 local
		t.Errorf("overnight window: %v", got)
	}
}

// The schedule picks the moment the plan could change, so delivery only reads users
// that can receive something.
func TestNextDelivery(t *testing.T) {
	cfg := DefaultConfig()
	next := func(c store.PushContext, sent int, at time.Time) *time.Time {
		return NextDelivery(cfg, c, PlanDelivery(cfg, c, sent, at), sent, at)
	}
	eq := func(name string, got *time.Time, want time.Time) {
		t.Helper()
		if got == nil || !got.Equal(want) {
			t.Errorf("%s: next = %v, want %v", name, got, want)
		}
	}
	// Everything pushed or settled: nothing to schedule.
	if got := next(pc(pending(1, "a", time.Hour)), 0, now); got != nil {
		t.Errorf("all sent: %v", got)
	}
	muted := pending(2, "b", time.Hour)
	muted.Muted = true
	if got := next(pc(muted, pending(3, "c", 30*time.Hour)), 0, now); got != nil {
		t.Errorf("muted + expired: %v", got)
	}
	off := pc(pending(1, "a", time.Hour))
	off.Prefs.Enabled = false
	if got := next(off, 0, now); got != nil {
		t.Errorf("off: %v", got)
	}
	// Inside the batching window: when the oldest waiting channel's window ends.
	eq("batching", next(pc(pending(1, "a", 3*time.Minute), pending(2, "b", time.Minute), pending(3, "a", time.Minute)), 0, now),
		now.Add(7*time.Minute))
	// One channel ready (pushed), another still batching: the other one's window end.
	eq("partly ready", next(pc(pending(1, "a", time.Hour), pending(2, "b", 4*time.Minute)), 0, now), now.Add(6*time.Minute))
	// Quiet hours: the start of the active window (08:00 local = 01:00 UTC next day).
	night := time.Date(2026, 12, 18, 16, 0, 0, 0, time.UTC) // 23:00 local
	eq("quiet hours", next(pc(pending(1, "a", time.Hour)), 0, night), time.Date(2026, 12, 19, 1, 0, 0, 0, time.UTC))
	// A batching window that ends after 22:00 waits for the morning.
	late := time.Date(2026, 12, 18, 14, 55, 0, 0, time.UTC) // 21:55 local
	fresh := pending(1, "a", 0)
	fresh.CreatedAt = late.Add(-time.Minute)
	eq("window ends in quiet hours", next(pc(fresh), 0, late), time.Date(2026, 12, 19, 1, 0, 0, 0, time.UTC))
	// Daily cap used up (before or by this run): the next local day's active window.
	eq("capped", next(pc(pending(1, "a", time.Hour)), 3, now), time.Date(2026, 12, 19, 1, 0, 0, 0, time.UTC))
	items := []store.PendingPush{pending(1, "a", 3*time.Hour), pending(2, "b", 2*time.Hour), pending(3, "c", 2*time.Minute)}
	eq("cap reached by this run", next(pc(items...), 2, now), time.Date(2026, 12, 19, 1, 0, 0, 0, time.UTC))
	// A partial load of a huge backlog: plan the rest at once.
	big := make([]store.PendingPush, store.MaxPendingPushLoad)
	for i := range big {
		big[i] = pending(int64(i+1), "a", time.Hour)
	}
	eq("backlog", next(pc(big...), 0, now), now)
}
