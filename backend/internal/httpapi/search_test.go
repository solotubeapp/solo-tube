package httpapi

import (
	"context"
	"encoding/json"
	"fmt"
	"net/url"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

type testVideo struct {
	id, channel, title, desc, transcript string
	level, pop                           float32
	status                               string
	duration                             int
	topic                                int16
	published                            time.Time
}

// addVideo inserts a video with an English track (search indexes it through the
// triggers) in the given status.
func addVideo(t *testing.T, st *store.Store, v testVideo) {
	t.Helper()
	ctx := context.Background()
	if v.duration == 0 {
		v.duration = 600
	}
	if v.status == "" {
		v.status = "ready"
	}
	if v.topic == 0 {
		v.topic = 5
	}
	if v.published.IsZero() {
		v.published = time.Now().Add(-24 * time.Hour)
	}
	_, err := st.UpsertVideoMeta(ctx, store.VideoMeta{ID: v.id, ChannelID: v.channel, Title: v.title, Description: v.desc,
		PublishedAt: v.published, DurationSec: v.duration}, "transcribed", "")
	must(t, err)
	must(t, st.SaveAnalysis(ctx, v.id, store.VideoAnalysis{Level: v.level, CEFR: "B1", Features: map[string]any{},
		Topics: map[int16]float32{v.topic: 1}, Tags: map[string]float32{}}))
	text := v.transcript
	if text == "" {
		text = "Hello everyone."
	}
	cues, _ := json.Marshal([]map[string]any{{"i": 1, "s": 0, "e": 2, "t": text}})
	score := float32(1)
	must(t, st.SaveTrack(ctx, store.Track{VideoID: v.id, Lang: "en", Kind: "original", Source: "stt", ModelVersion: "t",
		Cues: cues, CueCount: 1, QAScore: &score, Status: "published"}))
	must(t, st.SetVideoStatus(ctx, v.id, v.status, ""))
	_, err = st.Pool.Exec(ctx, `UPDATE videos SET popularity = $2 WHERE id = $1`, v.id, v.pop)
	must(t, err)
}

const cityID = "UCcity00000000000000000a"

func seedSearch(t *testing.T, e *env) {
	ctx := context.Background()
	topic := int16(5)
	must(t, e.st.UpsertChannel(ctx, store.Channel{ID: cityID, Title: "City Diaries", Description: "Slow travel vlogs in big cities.",
		SubscriberCount: 120000, DefaultTopicID: &topic}))
	for _, v := range []testVideo{
		{id: "travtitle01", channel: cityID, title: "Travel on a budget in London", level: 5, pop: 0.2},
		{id: "travdesc001", channel: cityID, title: "My week in Hanoi", desc: "A slow travel story.", level: 5, pop: 0.2},
		{id: "travtrans01", channel: cityID, title: "Cooking pasta at home", transcript: "We love to travel and cook.", level: 5, pop: 0.2, topic: 6},
		{id: "travhard001", channel: cityID, title: "Travel economics deep dive", level: 9.5, pop: 0.2},
		{id: "travshort01", channel: cityID, title: "Travel short", level: 5, status: "rejected", duration: 45},
		{id: "travproc001", channel: cityID, title: "Travel still processing", level: 5, status: "processing"},
		{id: "cafevideo01", channel: cityID, title: "Café culture in Paris", level: 5, pop: 0.9},
	} {
		addVideo(t, e.st, v)
	}
}

type searchResp struct {
	Match  string `json:"match"`
	Videos []struct {
		ID    string  `json:"id"`
		Level float64 `json:"level"`
	} `json:"videos"`
	Channels []struct {
		ID         string  `json:"id"`
		Title      string  `json:"title"`
		VideoCount int     `json:"video_count"`
		Following  bool    `json:"following"`
		LevelMin   float64 `json:"level_min"`
		LevelMax   float64 `json:"level_max"`
		TopicID    *int    `json:"topic_id"`
	} `json:"channels"`
	NextCursor string `json:"next_cursor"`
}

func (e *env) search(token string, params url.Values) (int, searchResp) {
	e.t.Helper()
	var out searchResp
	code := e.do("GET", "/v1/search?"+params.Encode(), token, nil, &out)
	return code, out
}

func videoIDs(r searchResp) []string {
	out := []string{}
	for _, v := range r.Videos {
		out = append(out, v.ID)
	}
	return out
}

func indexOf(list []string, id string) int {
	for i, x := range list {
		if x == id {
			return i
		}
	}
	return -1
}

func TestSearchRanking(t *testing.T) {
	e := setup(t)
	seedSearch(t, e)
	const alice = "dev:alice"
	e.do("PATCH", "/v1/me", alice, map[string]any{"level": 5, "topics": []int{1, 2, 5}, "onboarded": true}, nil)

	code, r := e.search(alice, url.Values{"q": {"travel"}})
	if code != 200 {
		t.Fatalf("search: %d", code)
	}
	got := videoIDs(r)
	if len(got) != 4 || got[0] != "travtitle01" {
		t.Fatalf("travel results = %v, want the title match at the right level first", got)
	}
	for _, bad := range []string{"travshort01", "travproc001"} {
		if indexOf(got, bad) >= 0 {
			t.Fatalf("%s must not be searchable (Short / not ready): %v", bad, got)
		}
	}
	if indexOf(got, "travdesc001") > indexOf(got, "travtrans01") {
		t.Fatalf("a description match must outrank a transcript-only match: %v", got)
	}
	if indexOf(got, "travhard001") < indexOf(got, "travtitle01") {
		t.Fatalf("level fit must break the tie between two title matches: %v", got)
	}
	if len(r.Channels) != 1 || r.Channels[0].ID != cityID || r.Channels[0].VideoCount != 5 || r.Channels[0].Following ||
		r.Channels[0].LevelMin != 5 || r.Channels[0].LevelMax != 9.5 || r.Channels[0].TopicID == nil || *r.Channels[0].TopicID != 5 {
		t.Fatalf("channels = %+v", r.Channels)
	}

	// Prefix (typeahead), stemming and accent folding.
	if _, r := e.search(alice, url.Values{"q": {"trav"}}); len(r.Videos) != 4 {
		t.Fatalf("prefix: %v", videoIDs(r))
	}
	if _, r := e.search(alice, url.Values{"q": {"travelling"}}); len(r.Videos) != 4 {
		t.Fatalf("stemming: %v", videoIDs(r))
	}
	for _, q := range []string{"cafe", "CAFÉ", "café"} {
		if _, r := e.search(alice, url.Values{"q": {q}}); len(r.Videos) != 1 || r.Videos[0].ID != "cafevideo01" {
			t.Fatalf("accents %q: %v", q, videoIDs(r))
		}
	}
	if _, r := e.search(alice, url.Values{"q": {"hanoi"}}); len(r.Videos) != 1 {
		t.Fatalf("title word: %v", videoIDs(r))
	}

	// "My level" drops the C2 video; a topic narrows to that topic.
	if _, r := e.search(alice, url.Values{"q": {"travel"}, "level": {"mine"}}); indexOf(videoIDs(r), "travhard001") >= 0 || len(r.Videos) != 3 {
		t.Fatalf("my level: %v", videoIDs(r))
	}
	if _, r := e.search(alice, url.Values{"q": {"travel"}, "topic": {"6"}}); len(r.Videos) != 1 || r.Videos[0].ID != "travtrans01" {
		t.Fatalf("topic filter: %v", videoIDs(r))
	}
	// Topic browsing without a query.
	if _, r := e.search(alice, url.Values{"topic": {"6"}}); len(r.Videos) != 1 {
		t.Fatalf("browse topic: %v", videoIDs(r))
	}
	if code, _ := e.search(alice, url.Values{"topic": {"11"}}); code != 400 {
		t.Fatalf("bad topic: %d", code)
	}

	// No video has every word: fall back to any word.
	if _, r := e.search(alice, url.Values{"q": {"travel zzqqxx"}}); r.Match != "any" || len(r.Videos) != 4 {
		t.Fatalf("fallback: %s %v", r.Match, videoIDs(r))
	}
	// Channels tab, and following shows up after a follow.
	e.do("PUT", "/v1/channels/"+cityID+"/follow", alice, nil, nil)
	if _, r := e.search(alice, url.Values{"q": {"city diaries"}, "type": {"channels"}}); len(r.Channels) != 1 || !r.Channels[0].Following || len(r.Videos) != 0 {
		t.Fatalf("channels tab: %+v", r)
	}
	if code, _ := e.search(alice, url.Values{"q": {"x"}, "type": {"bogus"}}); code != 400 {
		t.Fatalf("bad type: %d", code)
	}
	// A blocked channel disappears from search.
	e.do("POST", "/v1/videos/travtitle01/feedback", alice, map[string]string{"type": "block_channel"}, nil)
	if _, r := e.search(alice, url.Values{"q": {"travel"}}); len(r.Videos) != 0 {
		t.Fatalf("blocked channel still found: %v", videoIDs(r))
	}
}

// User input never reaches the tsquery parser as syntax.
func TestSearchEscaping(t *testing.T) {
	e := setup(t)
	seedSearch(t, e)
	for _, q := range []string{
		`travel'`, `travel & !(`, `travel:*`, `\travel\`, `'); DROP TABLE videos; --`, `travel | !london`,
		`<->`, `"travel"`, `trav*`, `travel:A`, `!!!`, `   `, `:*`, "travel\x00", "😀 travel",
	} {
		code, r := e.search("dev:alice", url.Values{"q": {q}})
		if code != 200 {
			t.Fatalf("q=%q: HTTP %d", q, code)
		}
		if q == `!!!` || q == `   ` || q == `:*` || q == `<->` {
			if len(r.Videos) != 0 {
				t.Fatalf("q=%q: no words must give no results, got %v", q, videoIDs(r))
			}
		}
	}
	if _, r := e.search("dev:alice", url.Values{"q": {`travel'); --`}}); len(r.Videos) == 0 {
		t.Fatal("punctuation must be ignored, not break the query")
	}
	var n int
	must(t, e.st.Pool.QueryRow(context.Background(), `SELECT count(*) FROM videos`).Scan(&n))
	if n == 0 {
		t.Fatal("videos table gone")
	}
	if got := store.BuildTSQuery(`it's a "test" & more!`, store.MatchAll, ""); got != "it & s & a & test & more:*" {
		t.Fatalf("tsquery = %q", got)
	}
	if got := store.BuildTSQuery(`lond`, store.MatchAll, "A"); got != "lond:*A" {
		t.Fatalf("weighted tsquery = %q", got)
	}
	if got := store.BuildTSQuery("a b c d e f g h i j", store.MatchAny, ""); got != "a | b | c | d | e | f | g | h:*" {
		t.Fatalf("word cap = %q", got)
	}
}

func TestSearchPagination(t *testing.T) {
	e := setup(t)
	seedSearch(t, e)
	for i := range 45 {
		addVideo(t, e.st, testVideo{id: fmt.Sprintf("pager%06d", i), channel: cityID, title: fmt.Sprintf("Pager lesson number %d", i),
			level: float32(3 + i%5), pop: float32(i%7) / 7})
	}
	seen := map[string]bool{}
	cursor := ""
	pages := 0
	for {
		p := url.Values{"q": {"pager"}}
		if cursor != "" {
			p.Set("cursor", cursor)
		}
		code, r := e.search("dev:alice", p)
		if code != 200 {
			t.Fatalf("page %d: %d", pages, code)
		}
		pages++
		if pages > 1 && len(r.Channels) != 0 {
			t.Fatal("channels only on the first page")
		}
		for _, v := range r.Videos {
			if seen[v.ID] {
				t.Fatalf("duplicate %s on page %d", v.ID, pages)
			}
			seen[v.ID] = true
		}
		if r.NextCursor == "" {
			break
		}
		cursor = r.NextCursor
	}
	if pages != 3 || len(seen) != 45 {
		t.Fatalf("pages=%d results=%d, want 3 pages / 45", pages, len(seen))
	}
	for _, c := range []string{"garbage", "eyJzIjoxfQ", "%%%"} {
		if code, _ := e.search("dev:alice", url.Values{"q": {"pager"}, "cursor": {c}}); code != 400 {
			t.Fatalf("cursor %q: %d", c, code)
		}
	}
}

func TestSearchSuggest(t *testing.T) {
	e := setup(t)
	seedSearch(t, e)
	var out struct {
		Suggestions []store.Suggestion `json:"suggestions"`
	}
	if code := e.do("GET", "/v1/search/suggest?q=lond", "dev:alice", nil, &out); code != 200 || len(out.Suggestions) != 1 ||
		out.Suggestions[0].ID != "travtitle01" || out.Suggestions[0].Kind != "video" {
		t.Fatalf("suggest: %d %+v", code, out)
	}
	// Titles only: "story" is in a description.
	if e.do("GET", "/v1/search/suggest?q=story", "dev:alice", nil, &out); len(out.Suggestions) != 0 {
		t.Fatalf("description matched a suggestion: %+v", out)
	}
	if e.do("GET", "/v1/search/suggest?q=cit", "dev:alice", nil, &out); len(out.Suggestions) == 0 || out.Suggestions[0].Kind != "channel" {
		t.Fatalf("channel suggestion: %+v", out)
	}
	if n, _ := e.rdb.Exists(context.Background(), "sugg:v1:lond").Result(); n != 1 {
		t.Fatal("suggestions must be cached in Redis")
	}
	if code := e.do("GET", "/v1/search/suggest?q=%27%29%3B", "dev:alice", nil, &out); code != 200 || len(out.Suggestions) != 0 {
		t.Fatalf("junk: %d %+v", code, out)
	}
}

// A renamed channel and edited subtitles reach the search index through the triggers.
func TestSearchIndexFollowsEdits(t *testing.T) {
	e := setup(t)
	seedSearch(t, e)
	ctx := context.Background()
	if _, r := e.search("dev:alice", url.Values{"q": {"wanderlust"}}); len(r.Videos) != 0 {
		t.Fatal("unexpected match")
	}
	must(t, e.st.UpsertChannel(ctx, store.Channel{ID: cityID, Title: "Wanderlust Diaries"}))
	if _, r := e.search("dev:alice", url.Values{"q": {"wanderlust"}}); len(r.Videos) != 5 {
		t.Fatalf("renamed channel: %v", videoIDs(r))
	}
	score := float32(1)
	must(t, e.st.SaveTrack(ctx, store.Track{VideoID: "cafevideo01", Lang: "en", Kind: "original", Source: "stt", ModelVersion: "t",
		Cues: json.RawMessage(`[{"i":1,"s":0,"e":2,"t":"The croissant is flaky."}]`), CueCount: 1, QAScore: &score, Status: "published"}))
	if _, r := e.search("dev:alice", url.Values{"q": {"croissants"}}); len(r.Videos) != 1 {
		t.Fatalf("new transcript: %v", videoIDs(r))
	}
}
