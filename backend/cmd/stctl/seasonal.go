package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"strconv"
	"strings"
	"text/tabwriter"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/app"
	"github.com/solotubeapp/solo-tube/backend/internal/httpapi"
	"github.com/solotubeapp/solo-tube/backend/internal/seasonal"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// Seasonal themes and channel vote admin (wave 3).
//
//	stctl theme status
//	stctl theme off | on                       kill switch: no pack anywhere / back to normal
//	stctl theme effects off | on               animations of every pack
//	stctl theme force <pack> [-for 72h | -until 2027-02-10T00:00:00+07:00]
//	stctl theme auto                           clear the override: packs follow their dates
//	stctl theme playlist <pack> list | add ID... | remove ID... | clear
//	stctl theme export-static -out FILE [-windows 8] [-video-ids a,b]   (no database)
//
//	stctl channel-vote board [-week YYYY-MM-DD]
//	stctl channel-vote pending
//	stctl channel-vote approve <id> [-channel UC...] [-title T] [-topic N] [-level "A2–B1"]
//	stctl channel-vote reject <id> -reason TEXT
//	stctl channel-vote winner [-week YYYY-MM-DD] [-id N] [-dry-run]
//
// Switches reach apps within the API's 30 s render cache plus THEME_MAX_AGE.

func themeCmd(ctx context.Context, d *app.Deps, args []string) error {
	if len(args) == 0 {
		return errUsage
	}
	st := d.Store
	switch args[0] {
	case "status":
		return themeStatus(ctx, d)
	case "off", "on":
		if err := st.SetSeasonalEnabled(ctx, args[0] == "on"); err != nil {
			return err
		}
		fmt.Fprintln(stdout, "seasonal themes", args[0])
	case "effects":
		if len(args) != 2 || (args[1] != "on" && args[1] != "off") {
			return errUsage
		}
		if err := st.SetSeasonalEffects(ctx, args[1] == "on"); err != nil {
			return err
		}
		fmt.Fprintln(stdout, "seasonal effects", args[1])
	case "force":
		fs := newFlagSet("theme force")
		dur := fs.Duration("for", 0, "how long (e.g. 72h); default until `stctl theme auto`")
		until := fs.String("until", "", "end time, RFC 3339")
		if len(args) < 2 {
			return errUsage
		}
		if err := fs.Parse(args[2:]); err != nil {
			return errUsage
		}
		pack := args[1]
		if _, ok := seasonal.Packs[pack]; !ok {
			return fmt.Errorf("unknown pack %q (known: %s)", pack, packIDs())
		}
		var end *time.Time
		switch {
		case *until != "":
			t, err := time.Parse(time.RFC3339, *until)
			if err != nil {
				return fmt.Errorf("-until: %w", err)
			}
			end = &t
		case *dur > 0:
			t := time.Now().Add(*dur)
			end = &t
		}
		if err := st.ForceSeasonalPack(ctx, pack, end); err != nil {
			return err
		}
		fmt.Fprintf(stdout, "forcing %s until %s\n", pack, orDash(end))
	case "auto":
		if err := st.ForceSeasonalPack(ctx, "", nil); err != nil {
			return err
		}
		fmt.Fprintln(stdout, "packs follow their date windows")
	case "playlist":
		return themePlaylist(ctx, d, args[1:])
	default:
		return errUsage
	}
	return nil
}

func packIDs() string {
	return strings.Join([]string{seasonal.Noel, seasonal.NewYear, seasonal.Tet, seasonal.TrungThu, seasonal.Halloween}, ", ")
}

func orDash(t *time.Time) string {
	if t == nil {
		return "cleared"
	}
	return t.In(seasonal.ICT).Format(time.RFC3339)
}

func themeStatus(ctx context.Context, d *app.Deps) error {
	c, err := d.Store.GetSeasonalConfig(ctx)
	if err != nil {
		return err
	}
	fmt.Fprintf(stdout, "env SEASONAL_THEMES=%v  enabled=%v  effects=%v\n", d.Cfg.SeasonalThemes, c.Enabled, c.EffectsEnabled)
	if c.ForcePack != nil {
		fmt.Fprintf(stdout, "forced: %s until %s\n", *c.ForcePack, orDash(c.ForceUntil))
	}
	now := time.Now()
	if w, ok := seasonal.ActiveAt(now); ok {
		fmt.Fprintf(stdout, "by date now: %s (%s – %s)\n", w.Pack, w.Start.Format(time.DateOnly), w.End.Format(time.DateOnly))
	} else {
		fmt.Fprintln(stdout, "by date now: none")
	}
	tw := tabwriter.NewWriter(stdout, 0, 4, 2, ' ', 0)
	fmt.Fprintln(tw, "UPCOMING\tSTARTS\tENDS (exclusive)\tCURATED")
	for _, w := range seasonal.Schedule(now, 6) {
		ids, err := d.Store.SeasonalPlaylistIDs(ctx, w.Pack)
		if err != nil {
			return err
		}
		fmt.Fprintf(tw, "%s\t%s\t%s\t%d\n", w.Pack, w.Start.Format(time.DateOnly), w.End.Format(time.DateOnly), len(ids))
	}
	return tw.Flush()
}

func themePlaylist(ctx context.Context, d *app.Deps, args []string) error {
	if len(args) < 2 {
		return errUsage
	}
	pack, op, ids := args[0], args[1], args[2:]
	if _, ok := seasonal.Packs[pack]; !ok {
		return fmt.Errorf("unknown pack %q (known: %s)", pack, packIDs())
	}
	var err error
	switch op {
	case "list":
		var cur []string
		if cur, err = d.Store.SeasonalPlaylistIDs(ctx, pack); err == nil {
			for i, id := range cur {
				fmt.Fprintf(stdout, "%2d  %s\n", i+1, id)
			}
		}
		return err
	case "add":
		if len(ids) == 0 {
			return errUsage
		}
		if err = d.Store.AddSeasonalPlaylistVideos(ctx, pack, ids); store.IsForeignKeyViolation(err) {
			return fmt.Errorf("unknown video id among %v (add videos with `stctl add-video` first)", ids)
		}
	case "remove":
		if len(ids) == 0 {
			return errUsage
		}
		err = d.Store.RemoveSeasonalPlaylistVideos(ctx, pack, ids)
	case "clear":
		err = d.Store.RemoveSeasonalPlaylistVideos(ctx, pack, nil)
	default:
		return errUsage
	}
	if err != nil {
		return err
	}
	d.Redis.Del(ctx, httpapi.ThemePlaylistKey(pack))
	fmt.Fprintln(stdout, "playlist", pack, op, "done")
	return nil
}

// staticTheme is deploy/web-preview/data/theme.json: the schedule the web preview
// (no backend) resolves by date on the device.
type staticTheme struct {
	Enabled     bool           `json:"enabled"`
	Effects     bool           `json:"effects"`
	GeneratedAt time.Time      `json:"generated_at"`
	Packs       []staticWindow `json:"packs"`
}

type staticPlaylist struct {
	Title    string   `json:"title"`
	Subtitle string   `json:"subtitle"`
	VideoIDs []string `json:"video_ids"`
	Sample   bool     `json:"sample,omitempty"` // the preview's videos are a sample, not picked for the season
}

type staticWindow struct {
	ID       string          `json:"id"`
	Name     string          `json:"name"`
	StartsAt time.Time       `json:"starts_at"`
	EndsAt   time.Time       `json:"ends_at"`
	Effect   string          `json:"effect"`
	Dark     seasonal.Colors `json:"dark"`
	Light    seasonal.Colors `json:"light"`
	Playlist staticPlaylist  `json:"playlist"`
}

// themeExportStatic writes the static preview's theme.json (no database needed).
func themeExportStatic(args []string) error {
	fs := newFlagSet("theme export-static")
	out := fs.String("out", "", "output file (theme.json)")
	n := fs.Int("windows", 10, "how many upcoming windows to include")
	vids := fs.String("video-ids", "", "comma-separated sample video ids for every playlist (the preview catalog has no seasonal videos)")
	from := fs.String("from", "", "start date YYYY-MM-DD (default today)")
	if err := fs.Parse(args); err != nil {
		return errUsage
	}
	if *out == "" {
		return errUsage
	}
	start := time.Now()
	if *from != "" {
		t, err := time.ParseInLocation(time.DateOnly, *from, seasonal.ICT)
		if err != nil {
			return err
		}
		start = t
	}
	var ids []string
	for _, v := range strings.Split(*vids, ",") {
		if v = strings.TrimSpace(v); v != "" {
			ids = append(ids, v)
		}
	}
	doc := staticTheme{Enabled: true, Effects: true, GeneratedAt: time.Now().UTC().Truncate(time.Second), Packs: []staticWindow{}}
	for _, w := range seasonal.Schedule(start, *n) {
		p := seasonal.Packs[w.Pack]
		doc.Packs = append(doc.Packs, staticWindow{
			ID: p.ID, Name: p.Name, StartsAt: w.Start, EndsAt: w.End, Effect: p.Effect, Dark: p.Dark, Light: p.Light,
			Playlist: staticPlaylist{Title: p.Playlist.Title, Subtitle: p.Playlist.Subtitle, VideoIDs: ids, Sample: len(ids) > 0},
		})
	}
	b, err := json.MarshalIndent(doc, "", "  ")
	if err != nil {
		return err
	}
	if err := os.WriteFile(*out, append(b, '\n'), 0o644); err != nil {
		return err
	}
	fmt.Fprintf(stdout, "wrote %d windows to %s\n", len(doc.Packs), *out)
	return nil
}

func channelVoteCmd(ctx context.Context, d *app.Deps, args []string) error {
	if len(args) == 0 {
		return errUsage
	}
	st := d.Store
	switch args[0] {
	case "board":
		fs := newFlagSet("channel-vote board")
		wk := fs.String("week", "", "Monday of the week, YYYY-MM-DD (default this week)")
		if err := fs.Parse(args[1:]); err != nil {
			return errUsage
		}
		week, err := parseWeek(*wk, 0)
		if err != nil {
			return err
		}
		b, err := st.ChannelVoteBoard(ctx, week, 50)
		if err != nil {
			return err
		}
		fmt.Fprintf(stdout, "week of %s · %d votes\n", week.Format(time.DateOnly), b.TotalVotes)
		return printSuggestions(b.Candidates)
	case "pending":
		list, err := st.PendingChannelSuggestions(ctx, 200)
		if err != nil {
			return err
		}
		return printSuggestions(list)
	case "approve":
		return approveSuggestion(ctx, d, args[1:])
	case "reject":
		fs := newFlagSet("channel-vote reject")
		reason := fs.String("reason", "", "shown to the learner who suggested it")
		if len(args) < 2 {
			return errUsage
		}
		id, err := strconv.ParseInt(args[1], 10, 64)
		if err != nil {
			return err
		}
		if err := fs.Parse(args[2:]); err != nil {
			return errUsage
		}
		if *reason == "" {
			return errors.New("-reason is required")
		}
		if err := st.RejectChannelSuggestion(ctx, id, *reason); err != nil {
			return err
		}
		fmt.Fprintln(stdout, "rejected", id)
	case "winner":
		return markWinner(ctx, d, args[1:])
	default:
		return errUsage
	}
	return nil
}

// parseWeek reads a YYYY-MM-DD (any day of the week) or, when empty, the week offset
// weeks from this one (-1 = last week).
func parseWeek(s string, offset int) (time.Time, error) {
	if s == "" {
		return store.VoteWeek(time.Now()).AddDate(0, 0, 7*offset), nil
	}
	t, err := time.ParseInLocation(time.DateOnly, s, seasonal.ICT)
	if err != nil {
		return t, fmt.Errorf("week: %w", err)
	}
	return store.VoteWeek(t), nil
}

func printSuggestions(list []store.ChannelSuggestion) error {
	tw := tabwriter.NewWriter(stdout, 0, 4, 2, ' ', 0)
	fmt.Fprintln(tw, "ID\tSTATUS\tVOTES\tCHANNEL\tTITLE\tINPUT")
	for _, c := range list {
		ch := "-"
		if c.ChannelID != nil {
			ch = *c.ChannelID
		}
		fmt.Fprintf(tw, "%d\t%s\t%d\t%s\t%s\t%s\n", c.ID, c.Status, c.Votes, ch, c.Title, c.Input)
	}
	return tw.Flush()
}

func approveSuggestion(ctx context.Context, d *app.Deps, args []string) error {
	fs := newFlagSet("channel-vote approve")
	channel := fs.String("channel", "", "YouTube channel id (UC...) when the suggestion has none")
	title := fs.String("title", "", "title (default: from YouTube)")
	topic := fs.Int("topic", 0, "topic id (1-10, not 7: TV Shows is retired)")
	level := fs.String("level", "", `level label shown on the board, e.g. "A2–B1"`)
	if len(args) < 1 {
		return errUsage
	}
	id, err := strconv.ParseInt(args[0], 10, 64)
	if err != nil {
		return err
	}
	if err := fs.Parse(args[1:]); err != nil {
		return errUsage
	}
	topicID, err := topicFlag(*topic)
	if err != nil {
		return err
	}
	cur, err := d.Store.GetChannelSuggestion(ctx, id)
	if err != nil {
		return err
	}
	ref := *channel
	if ref == "" && cur.ChannelID != nil {
		ref = *cur.ChannelID
	}
	if ref == "" {
		ref = cur.Input
	}
	r := store.ResolvedChannel{Title: *title, LevelLabel: *level, TopicID: topicID}
	if d.Cfg.YouTubeAPIKey != "" {
		ch, vet, err := d.Pipeline.YT.VetChannel(ctx, ref)
		if err != nil {
			return err
		}
		if !vet.OK {
			fmt.Fprintf(stdout, "warning: vetting says %s (approving anyway)\n", vet.Reason)
		}
		r.ChannelID, r.Handle, r.Thumb, r.Subscribers = ch.ID, ch.Handle, ch.ThumbnailURL, ch.Subscribers
		if r.Title == "" {
			r.Title = ch.Title
		}
	} else {
		if *channel == "" && cur.ChannelID == nil {
			return errors.New("no YOUTUBE_API_KEY: pass -channel UC... and -title")
		}
		r.ChannelID, r.Handle = ref, cur.Handle
		if r.Title == "" {
			r.Title = cur.Title
		}
		if r.Title == "" {
			return errors.New("no YOUTUBE_API_KEY: pass -title")
		}
	}
	if in, err := d.Store.ChannelInCatalog(ctx, r.ChannelID, r.Handle); err != nil {
		return err
	} else if in {
		return fmt.Errorf("%s is already in the catalog; reject the suggestion instead", r.ChannelID)
	}
	if err := d.Store.ApproveChannelSuggestion(ctx, id, r); err != nil {
		if store.IsUniqueViolation(err) {
			return fmt.Errorf("channel %s was already suggested; reject this duplicate", r.ChannelID)
		}
		return err
	}
	fmt.Fprintf(stdout, "suggestion %d is open for votes: %s (%s)\n", id, r.Title, r.ChannelID)
	return nil
}

// markWinner marks a week's winner, adds its channel to the catalog and queues a
// backfill crawl for the worker.
func markWinner(ctx context.Context, d *app.Deps, args []string) error {
	fs := newFlagSet("channel-vote winner")
	wk := fs.String("week", "", "any day of the voting week (default: last week)")
	pick := fs.Int64("id", 0, "suggestion id (default: the week's most voted)")
	dry := fs.Bool("dry-run", false, "only show the winner")
	if err := fs.Parse(args); err != nil {
		return errUsage
	}
	week, err := parseWeek(*wk, -1)
	if err != nil {
		return err
	}
	var c store.ChannelSuggestion
	if *pick > 0 {
		c, err = d.Store.GetChannelSuggestion(ctx, *pick)
	} else {
		c, err = d.Store.TopChannelSuggestion(ctx, week)
	}
	if errors.Is(err, store.ErrNotFound) {
		return fmt.Errorf("no open suggestion with votes in the week of %s", week.Format(time.DateOnly))
	}
	if err != nil {
		return err
	}
	if c.ChannelID == nil {
		return fmt.Errorf("suggestion %d has no channel id: approve it with -channel first", c.ID)
	}
	fmt.Fprintf(stdout, "week of %s: #%d %s (%s), %d votes\n", week.Format(time.DateOnly), c.ID, c.Title, *c.ChannelID, c.Votes)
	if *dry {
		return nil
	}
	var handle *string
	if c.Handle != "" {
		handle = &c.Handle
	}
	ch := store.Channel{ID: *c.ChannelID, Handle: handle, Title: c.Title, ThumbnailURL: c.ThumbnailURL, SubscriberCount: c.Subscribers, DefaultTopicID: c.TopicID}
	if d.Cfg.YouTubeAPIKey != "" {
		yc, err := d.Pipeline.YT.ResolveChannel(ctx, *c.ChannelID)
		if err != nil {
			return err
		}
		ch.Description, ch.UploadsPlaylistID, ch.VideoCount = yc.Description, yc.UploadsPlaylist, yc.Videos
	}
	if err := d.Store.UpsertChannel(ctx, ch); err != nil {
		return err
	}
	if _, err := d.Store.MarkChannelVoteWinner(ctx, c.ID, week); err != nil {
		return err
	}
	if err := d.Pipeline.EnqueueCrawl(ctx, ch.ID, true); err != nil {
		return fmt.Errorf("marked the winner but could not queue the crawl (run `stctl crawl -backfill %s`): %w", ch.ID, err)
	}
	for _, k := range []string{store.VoteWeek(time.Now()).Format(time.DateOnly), week.Format(time.DateOnly)} {
		d.Redis.Del(ctx, "cvote:board:"+k)
	}
	fmt.Fprintf(stdout, "added %s to the catalog and queued a backfill crawl\n", ch.ID)
	return nil
}

// topicFlag turns a -topic flag into a topic id: 0 means not given (nil); anything else
// must be an active topic (a retired one, such as 7 TV Shows, is refused).
func topicFlag(n int) (*int16, error) {
	if n == 0 {
		return nil, nil
	}
	if n < 1 || n > store.MaxTopicID || !store.ActiveTopic(int16(n)) {
		return nil, fmt.Errorf("-topic %d is not an active topic", n)
	}
	t := int16(n)
	return &t, nil
}
