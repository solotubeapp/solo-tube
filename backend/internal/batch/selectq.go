package batch

import (
	"context"
	"encoding/csv"
	"errors"
	"fmt"
	"io"
	"os"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/youtube"
)

// Item is one selected video in queue order.
type Item struct {
	ID           string    `json:"id"`
	ChannelID    string    `json:"channel_id"`
	Channel      string    `json:"channel"`
	ChannelThumb string    `json:"channel_thumb,omitempty"`
	ChannelSubs  int64     `json:"channel_subs,omitempty"`
	Topic        string    `json:"topic"`
	TopicID      int16     `json:"topic_id"`
	ChannelRank  int       `json:"channel_rank"`
	VideoRank    int       `json:"video_rank"` // 1 = channel's most viewed eligible video
	Title        string    `json:"title"`
	Description  string    `json:"description,omitempty"`
	Thumbnail    string    `json:"thumbnail,omitempty"`
	DurationSec  int       `json:"duration_sec"`
	Views        int64     `json:"views"`
	Likes        int64     `json:"likes"`
	PublishedAt  time.Time `json:"published_at"`
	// Captions: the creator uploaded captions, so the transcript can come from YouTube
	// instead of Whisper (no Groq quota).
	Captions bool `json:"captions,omitempty"`
}

// Queue is the ordered work list.
type Queue struct {
	GeneratedAt time.Time `json:"generated_at"`
	Items       []Item    `json:"items"`
}

// ChannelRow is one row of the research sheet (youtube-channels-by-topic.csv).
type ChannelRow struct {
	Topic   string
	TopicID int16
	Rank    int
	Name    string
	ID      string
}

// topic ids as fixed in migration 00001 (prefix match on the sheet's topic names).
var topicIDs = []struct {
	prefix string
	id     int16
}{
	{"business", 1}, {"tech", 2}, {"science", 3}, {"daily", 4}, {"travel", 5},
	{"food", 6}, {"tv", 7}, {"movie", 8}, {"history", 9}, {"entertain", 10},
}

// TopicID maps a sheet topic name to its id.
func TopicID(name string) (int16, bool) {
	n := strings.ToLower(strings.TrimSpace(name))
	for _, t := range topicIDs {
		if strings.HasPrefix(n, t.prefix) {
			return t.id, true
		}
	}
	return 0, false
}

// ReadChannels reads the sheet's CSV export and keeps the top N channels of each topic.
func ReadChannels(r io.Reader, top int) ([]ChannelRow, error) {
	cr := csv.NewReader(r)
	head, err := cr.Read()
	if err != nil {
		return nil, err
	}
	col := map[string]int{}
	for i, h := range head {
		col[strings.TrimSpace(strings.TrimPrefix(h, "\ufeff"))] = i
	}
	for _, need := range []string{"topic", "rank", "channel", "channel_id"} {
		if _, ok := col[need]; !ok {
			return nil, fmt.Errorf("csv is missing column %q", need)
		}
	}
	var rows []ChannelRow
	for {
		rec, err := cr.Read()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return nil, err
		}
		rank, _ := strconv.Atoi(strings.TrimSpace(rec[col["rank"]]))
		if rank < 1 || rank > top {
			continue
		}
		tid, ok := TopicID(rec[col["topic"]])
		if !ok {
			return nil, fmt.Errorf("unknown topic %q", rec[col["topic"]])
		}
		id := strings.TrimSpace(rec[col["channel_id"]])
		if !strings.HasPrefix(id, "UC") {
			return nil, fmt.Errorf("row %q has no channel id", rec[col["channel"]])
		}
		rows = append(rows, ChannelRow{Topic: strings.TrimSpace(rec[col["topic"]]), TopicID: tid, Rank: rank,
			Name: strings.TrimSpace(rec[col["channel"]]), ID: id})
	}
	return rows, nil
}

// YouTube is the part of the Data API client that selection needs.
type YouTube interface {
	ResolveChannel(ctx context.Context, ref string) (youtube.Channel, error)
	UploadIDs(ctx context.Context, playlistID string, max int) ([]string, error)
	Videos(ctx context.Context, ids []string) ([]youtube.Video, error)
}

// SelectOptions control video selection.
type SelectOptions struct {
	PerChannel  int           // videos kept per channel (most viewed eligible first)
	Window      int           // newest uploads looked at per channel
	MaxDuration time.Duration // longest video kept (plan: 40 min)
	Workers     int
}

// Select picks each channel's most viewed eligible videos (1-40 min, public, embeddable,
// no Shorts/live/kids, English when declared) and orders them so topics take turns:
// round r holds the r-th best video of every channel, interleaved topic by topic and
// channel rank by channel rank. Channels that fail are reported and skipped.
func Select(ctx context.Context, yt YouTube, rows []ChannelRow, o SelectOptions) (Queue, []error) {
	if o.Workers <= 0 {
		o.Workers = 4
	}
	type result struct {
		row   ChannelRow
		items []Item
		err   error
	}
	results := make([]result, len(rows))
	var wg sync.WaitGroup
	sem := make(chan struct{}, o.Workers)
	for i, row := range rows {
		wg.Add(1)
		go func() {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()
			items, err := selectChannel(ctx, yt, row, o)
			results[i] = result{row, items, err}
		}()
	}
	wg.Wait()

	var errs []error
	// byTopic[topicID] = channels in rank order, each with its ranked videos.
	byTopic := map[int16][][]Item{}
	var topics []int16
	for _, r := range results {
		if r.err != nil {
			errs = append(errs, fmt.Errorf("%s (%s): %w", r.row.Name, r.row.ID, r.err))
			continue
		}
		if _, ok := byTopic[r.row.TopicID]; !ok {
			topics = append(topics, r.row.TopicID)
		}
		byTopic[r.row.TopicID] = append(byTopic[r.row.TopicID], r.items)
	}
	sort.Slice(topics, func(i, j int) bool { return topics[i] < topics[j] })
	for _, t := range topics {
		chs := byTopic[t]
		sort.SliceStable(chs, func(i, j int) bool { return rankOf(chs[i]) < rankOf(chs[j]) })
	}
	q := Queue{GeneratedAt: time.Now().UTC()}
	seen := map[string]bool{}
	maxCh := 0
	for _, t := range topics {
		maxCh = max(maxCh, len(byTopic[t]))
	}
	for round := 0; round < o.PerChannel; round++ {
		for c := 0; c < maxCh; c++ {
			for _, t := range topics {
				chs := byTopic[t]
				if c >= len(chs) || round >= len(chs[c]) {
					continue
				}
				it := chs[c][round]
				if seen[it.ID] { // a video can sit in two topics' sheets (same channel twice)
					continue
				}
				seen[it.ID] = true
				q.Items = append(q.Items, it)
			}
		}
	}
	CaptionsFirst(&q)
	return q, errs
}

// CaptionsFirst moves videos with creator captions to the front, keeping the topic
// rotation inside each group (Quoc, 2026-12-19: get a first batch of videos fast;
// Groq's daily audio goes to the videos that have no captions).
func CaptionsFirst(q *Queue) {
	sort.SliceStable(q.Items, func(i, j int) bool { return q.Items[i].Captions && !q.Items[j].Captions })
}

// AnnotateCaptions looks up which queued videos have creator captions (one YouTube
// call per 50 videos) and puts those first. It returns how many have captions.
func AnnotateCaptions(ctx context.Context, yt YouTube, q *Queue) (int, error) {
	ids := make([]string, len(q.Items))
	for i, it := range q.Items {
		ids[i] = it.ID
	}
	vids, err := yt.Videos(ctx, ids)
	if err != nil {
		return 0, err
	}
	has := make(map[string]bool, len(vids))
	for _, v := range vids {
		has[v.ID] = v.Captions
	}
	n := 0
	for i := range q.Items {
		q.Items[i].Captions = has[q.Items[i].ID]
		if q.Items[i].Captions {
			n++
		}
	}
	CaptionsFirst(q)
	return n, nil
}

func rankOf(items []Item) int {
	if len(items) == 0 {
		return 1 << 30
	}
	return items[0].ChannelRank
}

func selectChannel(ctx context.Context, yt YouTube, row ChannelRow, o SelectOptions) ([]Item, error) {
	ch, err := yt.ResolveChannel(ctx, row.ID)
	if err != nil {
		return nil, err
	}
	if ch.MadeForKids {
		return nil, errors.New("channel is made for kids")
	}
	ids, err := yt.UploadIDs(ctx, ch.UploadsPlaylist, o.Window)
	if err != nil {
		return nil, err
	}
	vids, err := yt.Videos(ctx, ids)
	if err != nil {
		return nil, err
	}
	var ok []youtube.Video
	for _, v := range vids {
		if good, _ := youtube.Eligibility(v, o.MaxDuration); !good {
			continue
		}
		if strings.Contains(strings.ToLower(v.Title+" "+v.Description), "#shorts") {
			continue
		}
		ok = append(ok, v)
	}
	sort.SliceStable(ok, func(i, j int) bool { return ok[i].Views > ok[j].Views })
	if len(ok) > o.PerChannel {
		ok = ok[:o.PerChannel]
	}
	items := make([]Item, 0, len(ok))
	name := ch.Title
	if name == "" {
		name = row.Name
	}
	for i, v := range ok {
		items = append(items, Item{
			ID: v.ID, ChannelID: ch.ID, Channel: name, ChannelThumb: ch.ThumbnailURL, ChannelSubs: ch.Subscribers,
			Topic: row.Topic, TopicID: row.TopicID, ChannelRank: row.Rank, VideoRank: i + 1,
			Title: v.Title, Description: clip(v.Description, 1000), Thumbnail: v.ThumbnailURL,
			DurationSec: int(v.Duration.Seconds()), Views: v.Views, Likes: v.Likes, PublishedAt: v.PublishedAt,
			Captions: v.Captions,
		})
	}
	return items, nil
}

// WriteQueue saves the queue atomically.
func WriteQueue(p Paths, q Queue) error { return writeJSON(p.Queue(), q) }

// ReadQueue loads the queue.
func ReadQueue(p Paths) (Queue, error) {
	var q Queue
	err := readJSON(p.Queue(), &q)
	if errors.Is(err, os.ErrNotExist) {
		return q, fmt.Errorf("no queue yet: run `batch select` first")
	}
	return q, err
}

func clip(s string, n int) string {
	r := []rune(s)
	if len(r) <= n {
		return s
	}
	return string(r[:n])
}
