package notify

import (
	"context"
	"fmt"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/google/uuid"
	"golang.org/x/sync/errgroup"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// Push is one push message to all of a user's devices.
type Push struct {
	Message
	NotificationIDs []int64
}

// Plan is what to do with one user's pending notifications right now.
type Plan struct {
	Pushes []Push
	// Final states for notifications that will not be pushed (they stay in the inbox).
	Expired, Off, Muted, NoDevice []int64
	// Everything else stays pending: outside active hours, daily cap reached, or still
	// inside the batching window.
}

// InActiveHours reports whether now falls inside the user's local active window.
func InActiveHours(p store.NotificationPrefs, now time.Time) bool {
	local := now.UTC().Add(time.Duration(p.UTCOffsetMin) * time.Minute)
	m := int16(local.Hour()*60 + local.Minute())
	if p.ActiveStartMin == p.ActiveEndMin {
		return true // a zero-length window means "any time"
	}
	if p.ActiveStartMin < p.ActiveEndMin {
		return m >= p.ActiveStartMin && m < p.ActiveEndMin
	}
	return m >= p.ActiveStartMin || m < p.ActiveEndMin // window spans midnight
}

// LocalDayStart is the UTC instant of the user's last local midnight (cap window).
func LocalDayStart(p store.NotificationPrefs, now time.Time) time.Time {
	off := time.Duration(p.UTCOffsetMin) * time.Minute
	local := now.UTC().Add(off)
	return time.Date(local.Year(), local.Month(), local.Day(), 0, 0, 0, 0, time.UTC).Add(-off)
}

type channelGroup struct {
	channelID, title string
	items            []store.PendingPush // oldest first
}

func (g channelGroup) newest() store.PendingPush { return g.items[len(g.items)-1] }

// PlanDelivery applies the owner's rules to one user's pending notifications.
// Pure function of its inputs, so every rule is tested with a fixed clock.
func PlanDelivery(cfg Config, pc store.PushContext, sentToday int, now time.Time) Plan {
	var plan Plan
	var live []store.PendingPush
	for _, it := range pc.Pending {
		switch {
		case now.Sub(it.CreatedAt) > cfg.MaxPushAge:
			plan.Expired = append(plan.Expired, it.ID)
		case !pc.Prefs.Enabled:
			plan.Off = append(plan.Off, it.ID)
		case it.Muted:
			plan.Muted = append(plan.Muted, it.ID)
		case len(pc.Tokens) == 0:
			plan.NoDevice = append(plan.NoDevice, it.ID)
		default:
			live = append(live, it)
		}
	}
	if len(live) == 0 || !InActiveHours(pc.Prefs, now) {
		return plan
	}
	remaining := cfg.DailyCap - sentToday
	if remaining <= 0 {
		return plan
	}
	// One group per channel; a group is ready once its first video has waited out the
	// batching window, so a burst of uploads becomes a single push.
	byChannel := map[string]*channelGroup{}
	var groups []*channelGroup
	for _, it := range live {
		g := byChannel[it.ChannelID]
		if g == nil {
			g = &channelGroup{channelID: it.ChannelID, title: it.ChannelTitle}
			byChannel[it.ChannelID] = g
			groups = append(groups, g)
		}
		g.items = append(g.items, it)
	}
	var ready []channelGroup
	for _, g := range groups {
		if now.Sub(g.items[0].CreatedAt) >= cfg.BatchDelay {
			ready = append(ready, *g)
		}
	}
	if len(ready) == 0 {
		return plan
	}
	sort.SliceStable(ready, func(i, j int) bool { return ready[i].newest().CreatedAt.After(ready[j].newest().CreatedAt) })
	lang := strings.ToUpper(pc.NativeLang)
	if lang == "" {
		lang = "VI"
	}
	if len(ready) <= remaining {
		for _, g := range ready {
			plan.Pushes = append(plan.Pushes, channelPush(g, lang))
		}
		return plan
	}
	// More channels than pushes left today: the newest get their own push and the rest
	// share one summary, so nothing is silently dropped and the cap still holds.
	for _, g := range ready[:remaining-1] {
		plan.Pushes = append(plan.Pushes, channelPush(g, lang))
	}
	plan.Pushes = append(plan.Pushes, summaryPush(ready[remaining-1:], lang))
	return plan
}

func ids(items []store.PendingPush) []int64 {
	out := make([]int64, len(items))
	for i, it := range items {
		out[i] = it.ID
	}
	return out
}

func channelPush(g channelGroup, lang string) Push {
	newest := g.newest()
	m := Message{
		CollapseKey: "ch_" + g.channelID,
		Data: map[string]string{
			"type": "new_video", "channel_id": g.channelID, "video_id": newest.VideoID,
			"route": "/watch/" + newest.VideoID,
		},
	}
	if len(g.items) == 1 {
		m.Title = g.title + " posted a new video"
		m.Body = "“" + newest.VideoTitle + "” · EN + " + lang + " subtitles ready"
	} else {
		m.Title = g.title + " posted " + strconv.Itoa(len(g.items)) + " new videos"
		m.Body = "“" + newest.VideoTitle + "” and " + plural(len(g.items)-1, "more") + " · EN + " + lang + " subtitles ready"
	}
	m.ImageURL = "https://i.ytimg.com/vi/" + newest.VideoID + "/mqdefault.jpg"
	p := Push{Message: m, NotificationIDs: ids(g.items)}
	p.Data["notification_ids"] = joinIDs(p.NotificationIDs)
	return p
}

func summaryPush(groups []channelGroup, lang string) Push {
	var all []store.PendingPush
	names := make([]string, 0, len(groups))
	for _, g := range groups {
		all = append(all, g.items...)
		names = append(names, g.title)
	}
	var who string
	switch len(names) {
	case 1:
		who = names[0]
	case 2:
		who = names[0] + " and " + names[1]
	default:
		who = names[0] + ", " + names[1] + " and " + plural(len(names)-2, "more")
	}
	p := Push{
		Message: Message{
			Title:       "New videos from your channels",
			Body:        who + " posted new videos · EN + " + lang + " subtitles ready",
			CollapseKey: "summary",
			Data:        map[string]string{"type": "new_videos", "route": "/notifications"},
		},
		NotificationIDs: ids(all),
	}
	p.Data["notification_ids"] = joinIDs(p.NotificationIDs)
	return p
}

func plural(n int, word string) string { return strconv.Itoa(n) + " " + word }

func joinIDs(v []int64) string {
	s := make([]string, len(v))
	for i, id := range v {
		s[i] = strconv.FormatInt(id, 10)
	}
	return strings.Join(s, ",")
}

// DeliverAll runs delivery for every user with pending notifications.
func (s *Service) DeliverAll(ctx context.Context) error {
	after := uuid.Nil
	for {
		users, err := s.Store.UsersWithPendingPush(ctx, after, 500)
		if err != nil {
			return err
		}
		g, gctx := errgroup.WithContext(ctx)
		g.SetLimit(16)
		for _, u := range users {
			g.Go(func() error {
				if err := s.DeliverUser(gctx, u); err != nil {
					s.Log.Warn("push delivery failed", "user", u, "err", err)
				}
				return nil
			})
		}
		_ = g.Wait()
		if err := ctx.Err(); err != nil {
			return err
		}
		if len(users) < 500 {
			return nil
		}
		after = users[len(users)-1]
	}
}

// DeliverUser plans and sends one user's pushes.
func (s *Service) DeliverUser(ctx context.Context, user uuid.UUID) error {
	now := s.now()
	pc, err := s.Store.LoadPushContext(ctx, user)
	if err != nil {
		return err
	}
	if s.Sender == nil {
		pc.Tokens = nil // push not configured: everything goes to the inbox only
	}
	sent, err := s.Store.PushesSince(ctx, user, LocalDayStart(pc.Prefs, now))
	if err != nil {
		return err
	}
	plan := PlanDelivery(s.Cfg, pc, sent, now)
	for state, list := range map[string][]int64{"expired": plan.Expired, "off": plan.Off, "muted": plan.Muted, "no_device": plan.NoDevice} {
		if err := s.Store.SetPushState(ctx, list, state, now); err != nil {
			return err
		}
	}
	tokens := pc.Tokens
	for _, p := range plan.Pushes {
		results, err := s.Sender.Send(ctx, tokens, p.Message)
		if err != nil {
			return fmt.Errorf("send push: %w", err)
		}
		var dead, alive []string
		ok := 0
		for _, r := range results {
			switch {
			case r.Err == nil:
				ok++
				alive = append(alive, r.Token)
			case r.Invalid:
				dead = append(dead, r.Token)
			default:
				alive = append(alive, r.Token)
				s.Log.Warn("push to device failed", "user", user, "err", r.Err)
			}
		}
		if len(dead) > 0 {
			if _, err := s.Store.ClearPushTokens(ctx, dead); err != nil {
				return err
			}
		}
		tokens = alive
		switch {
		case ok > 0:
			if err := s.Store.RecordPush(ctx, user, p.NotificationIDs, ok, now); err != nil {
				return err
			}
		case len(alive) == 0:
			// Every token was dead: the user has no reachable device any more.
			return s.Store.SetPushState(ctx, plan.allPushIDs(), "no_device", now)
		default:
			return nil // transient failure: stays pending, the next run retries
		}
	}
	return nil
}

func (p Plan) allPushIDs() []int64 {
	var out []int64
	for _, x := range p.Pushes {
		out = append(out, x.NotificationIDs...)
	}
	return out
}
