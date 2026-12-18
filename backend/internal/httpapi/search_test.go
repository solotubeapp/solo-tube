package httpapi

import (
	"context"
	"encoding/json"
	"fmt"
	"net/url"
	"strings"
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
	if got := store.BuildTSQuery("a b c d e f g h i j", store.MatchAny, ""); got != "a | b | c | d | e | f | g | h" {
		t.Fatalf("word cap = %q", got)
	}
	// A one-letter last word is a whole word, never a prefix ("t:*" matches most of the catalog).
	if got := store.BuildTSQuery("learn e", store.MatchAll, ""); got != "learn & e" {
		t.Fatalf("one-letter last word = %q", got)
	}
	if got := store.BuildTSQuery("lo", store.MatchAll, "A"); got != "lo:*A" {
		t.Fatalf("two-letter prefix = %q", got)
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
	// One letter is too short to suggest for (and never reaches the database or the cache);
	// a trailing letter after whole words is ignored until it grows.
	for _, q := range []string{"t", "C", "é"} {
		if code := e.do("GET", "/v1/search/suggest?q="+url.QueryEscape(q), "dev:alice", nil, &out); code != 200 || len(out.Suggestions) != 0 {
			t.Fatalf("suggest %q: %d %+v", q, code, out)
		}
	}
	for _, k := range []string{"sugg:v1:t", "sugg:v1:c", "sugg:v1:é", "sugg:v1:"} {
		if n, _ := e.rdb.Exists(context.Background(), k).Result(); n != 0 {
			t.Fatalf("one-letter query cached as %q", k)
		}
	}
	if e.do("GET", "/v1/search/suggest?q=lond+t", "dev:alice", nil, &out); len(out.Suggestions) != 1 || out.Suggestions[0].ID != "travtitle01" {
		t.Fatalf("trailing letter: %+v", out)
	}
	if e.do("GET", "/v1/search/suggest?q=ci", "dev:alice", nil, &out); len(out.Suggestions) == 0 {
		t.Fatalf("two letters: %+v", out)
	}
	for in, want := range map[string]string{"t": "[]", "travel t": "[travel]", "travel to": "[travel to]", "  ": "[]"} {
		if got := fmt.Sprint(store.SuggestQuery(in)); got != want {
			t.Errorf("SuggestQuery(%q) = %s, want %s", in, got, want)
		}
	}
}

// Candidates are chosen in rank order: a cap smaller than the number of matches keeps
// exactly the best ones (the uncapped ranking's head), every time, and ineligible
// videos never take a slot.
func TestSearchCandidatesInRankOrder(t *testing.T) {
	e := setup(t)
	seedSearch(t, e)
	ctx := context.Background()
	user := e.userID("dev:alice")
	for i := range 30 {
		addVideo(t, e.st, testVideo{id: fmt.Sprintf("lesson%05d", i), channel: cityID, title: fmt.Sprintf("Lesson %d", i),
			level: float32(2 + i%8), pop: float32((i*7)%30) / 30})
		// Subtitle-only matches, and popular videos that are not ready (must not use a slot).
		addVideo(t, e.st, testVideo{id: fmt.Sprintf("zebra%06d", i), channel: cityID, title: fmt.Sprintf("Animals %d", i),
			transcript: "The zebra runs.", level: 5, pop: float32(i) / 30})
		addVideo(t, e.st, testVideo{id: fmt.Sprintf("hidden%05d", i), channel: cityID, title: fmt.Sprintf("Lesson draft %d", i),
			transcript: "A zebra draft.", level: 5, pop: 1, status: "processing"})
	}
	run := func(q string, cap int) []string {
		t.Helper()
		hits, err := e.st.SearchVideos(ctx, user, store.SearchParams{TSQuery: store.BuildTSQuery(q, store.MatchAll, ""), Level: 5,
			Limit: 100, CandidateCap: cap})
		must(t, err)
		ids := make([]string, len(hits))
		for i, h := range hits {
			ids[i] = h.ID
		}
		return ids
	}
	full := run("lesson", 0)
	if len(full) != 30 {
		t.Fatalf("uncapped: %d results %v", len(full), full)
	}
	for range 3 {
		if got := run("lesson", 7); fmt.Sprint(got) != fmt.Sprint(full[:7]) {
			t.Fatalf("capped candidates are not the best matches:\n got %v\nwant %v", got, full[:7])
		}
	}
	// Subtitle-only matches: the most popular ready ones.
	got := run("zebra", 5)
	want := []string{"zebra000029", "zebra000028", "zebra000027", "zebra000026", "zebra000025"}
	if fmt.Sprint(got) != fmt.Sprint(want) {
		t.Fatalf("transcript candidates = %v, want %v", got, want)
	}
	// Paging through a capped query never repeats or skips.
	seen := map[string]bool{}
	var after *float64
	afterID := ""
	for {
		hits, err := e.st.SearchVideos(ctx, user, store.SearchParams{TSQuery: store.BuildTSQuery("lesson", store.MatchAll, ""), Level: 5,
			Limit: 4, CandidateCap: 10, AfterScore: after, AfterID: afterID})
		must(t, err)
		for _, h := range hits {
			if seen[h.ID] {
				t.Fatalf("%s twice", h.ID)
			}
			seen[h.ID] = true
		}
		if len(hits) < 4 {
			break
		}
		last := hits[len(hits)-1]
		after, afterID = &last.Score, last.ID
	}
	if len(seen) != 10 {
		t.Fatalf("pages covered %d of 10 candidates", len(seen))
	}
	for _, id := range full[:10] {
		if !seen[id] {
			t.Fatalf("best match %s missing from the pages", id)
		}
	}
}

// Videos that existed before search get their documents from the batched, resumable
// backfill job; partitioned indexes are completed partition by partition.
func TestMaintenanceJobs(t *testing.T) {
	e := setup(t)
	seedSearch(t, e)
	ctx := context.Background()
	// The catalog as the migration finds it in production: no search documents yet.
	_, err := e.st.Pool.Exec(ctx, `DELETE FROM video_search;
		UPDATE maintenance_jobs SET done_at = NULL, cursor = '' WHERE job = 'video_search_backfill'`)
	must(t, err)
	if _, r := e.search("dev:alice", url.Values{"q": {"travel"}}); len(r.Videos) != 0 {
		t.Fatalf("documents left: %v", videoIDs(r))
	}
	var total, batches int
	for {
		n, done, err := e.st.BackfillVideoSearch(ctx, 3)
		must(t, err)
		total += n
		batches++
		if done {
			break
		}
		if batches > 20 {
			t.Fatal("backfill does not finish")
		}
	}
	var videos int
	must(t, e.st.Pool.QueryRow(ctx, `SELECT count(*) FROM videos`).Scan(&videos))
	if total != videos || batches != videos/3+1 {
		t.Fatalf("indexed %d of %d videos in %d batches", total, videos, batches)
	}
	_, r := e.search("dev:alice", url.Values{"q": {"travel"}})
	if ids := videoIDs(r); indexOf(ids, "travtitle01") < 0 || indexOf(ids, "travtrans01") < 0 {
		t.Fatalf("after backfill: %v (title and transcript matches expected)", ids)
	}
	if n, done, err := e.st.BackfillVideoSearch(ctx, 3); err != nil || !done || n != 0 {
		t.Fatalf("finished job ran again: %d %v %v", n, done, err)
	}
	// Resumable: a document deleted behind the cursor is not revisited, one ahead is.
	_, err = e.st.Pool.Exec(ctx, `DELETE FROM video_search WHERE video_id = 'travtitle01';
		UPDATE maintenance_jobs SET done_at = NULL, cursor = 'cafevideo01' WHERE job = 'video_search_backfill'`)
	must(t, err)
	if n, done, err := e.st.BackfillVideoSearch(ctx, 100); err != nil || !done || n != 1 {
		t.Fatalf("resumed: %d %v %v", n, done, err)
	}

	// The clip-view index on events (created ON ONLY the partitioned parent) is completed.
	valid := func() bool {
		var v bool
		must(t, e.st.Pool.QueryRow(ctx, `SELECT indisvalid FROM pg_index WHERE indexrelid = 'events_user_clip_view_idx'::regclass`).Scan(&v))
		return v
	}
	if valid() {
		t.Fatal("the parent index should wait for the partitions of 00001")
	}
	var built []store.PartitionIndex
	must(t, e.st.BuildPartitionIndexes(ctx, func(ix store.PartitionIndex) { built = append(built, ix) }))
	var parts int
	must(t, e.st.Pool.QueryRow(ctx, `SELECT count(*) FROM pg_inherits WHERE inhparent = 'events'::regclass`).Scan(&parts))
	if len(built) != parts || parts == 0 || !valid() {
		t.Fatalf("built %v for %d partitions, valid=%v", built, parts, valid())
	}
	if !strings.HasPrefix(built[0].Index, built[0].Partition+"_user_clip_view_idx") {
		t.Fatalf("index name = %+v", built[0])
	}
	built = nil
	must(t, e.st.BuildPartitionIndexes(ctx, func(ix store.PartitionIndex) { built = append(built, ix) }))
	must(t, e.st.EnsureEventPartitions(ctx, 6)) // new partitions get the index themselves
	if len(built) != 0 || !valid() {
		t.Fatalf("second run built %v, valid=%v", built, valid())
	}
	var missing int
	must(t, e.st.Pool.QueryRow(ctx, `
		SELECT count(*) FROM pg_inherits p WHERE p.inhparent = 'events'::regclass AND NOT EXISTS (
			SELECT 1 FROM pg_inherits h JOIN pg_index i ON i.indexrelid = h.inhrelid
			WHERE h.inhparent = 'events_user_clip_view_idx'::regclass AND i.indrelid = p.inhrelid)`).Scan(&missing))
	if missing != 0 {
		t.Fatalf("%d partitions without the index", missing)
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
