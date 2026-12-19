package httpapi

import (
	"context"
	"encoding/json"
	"fmt"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

type listedResp struct {
	Items []struct {
		ID          string  `json:"id"`
		At          string  `json:"at"`
		PositionSec float64 `json:"position_sec"`
	} `json:"items"`
	NextCursor string `json:"next_cursor"`
	Total      *int   `json:"total"`
}

func (l listedResp) ids() []string {
	out := make([]string, len(l.Items))
	for i, it := range l.Items {
		out[i] = it.ID
	}
	return out
}

func TestSavedVideos(t *testing.T) {
	e := setup(t)
	const alice = "dev:alice"
	var page listedResp
	if code := e.do("GET", "/v1/me/saved-videos", alice, nil, &page); code != 200 || len(page.Items) != 0 || page.Total == nil || *page.Total != 0 {
		t.Fatalf("empty list: %d %+v", code, page)
	}
	for _, id := range []string{"vid00000002", "vid00000001", "vid00000003"} {
		if code := e.do("PUT", "/v1/videos/"+id+"/save", alice, nil, nil); code != 204 {
			t.Fatalf("save %s: %d", id, code)
		}
		time.Sleep(2 * time.Millisecond) // distinct saved_at
	}
	// Saving again is a no-op that keeps the first time (the order does not change).
	if code := e.do("PUT", "/v1/videos/vid00000002/save", alice, nil, nil); code != 204 {
		t.Fatalf("resave: %d", code)
	}
	if code := e.do("PUT", "/v1/videos/zzzzzzzzzzz/save", alice, nil, nil); code != 404 {
		t.Fatalf("unknown video: %d", code)
	}
	if code := e.do("GET", "/v1/me/saved-videos", alice, nil, &page); code != 200 || fmt.Sprint(page.ids()) != "[vid00000003 vid00000001 vid00000002]" ||
		*page.Total != 3 || page.NextCursor != "" {
		t.Fatalf("saved list: %d %+v", code, page)
	}
	// Another learner's list is separate.
	var bob listedResp
	if e.do("GET", "/v1/me/saved-videos", "dev:bob", nil, &bob); len(bob.Items) != 0 {
		t.Fatalf("bob sees alice's list: %+v", bob)
	}
	if code := e.do("DELETE", "/v1/videos/vid00000001/save", alice, nil, nil); code != 204 {
		t.Fatalf("unsave: %d", code)
	}
	if code := e.do("DELETE", "/v1/videos/vid00000001/save", alice, nil, nil); code != 204 {
		t.Fatalf("unsave again: %d", code)
	}
	if e.do("GET", "/v1/me/saved-videos", alice, nil, &page); fmt.Sprint(page.ids()) != "[vid00000003 vid00000002]" || *page.Total != 2 {
		t.Fatalf("after unsave: %+v", page)
	}
	if code := e.do("GET", "/v1/me/saved-videos?cursor=nope", alice, nil, nil); code != 400 {
		t.Fatalf("bad cursor: %d", code)
	}

	// Keyset paging (store level, one per page) walks the list without gaps or repeats.
	ctx := context.Background()
	uid, err := e.st.UpsertUser(ctx, store.Identity{FirebaseUID: "dev:alice", Provider: "dev"})
	must(t, err)
	var walked []string
	var ts time.Time
	var last string
	for i := 0; i < 5; i++ {
		items, err := e.st.SavedVideos(ctx, uid, ts, last, 1)
		must(t, err)
		if len(items) == 0 {
			break
		}
		walked = append(walked, items[0].ID)
		ts, last = items[0].At, items[0].ID
	}
	if fmt.Sprint(walked) != "[vid00000003 vid00000002]" {
		t.Fatalf("keyset walk: %v", walked)
	}
	// A cursor made by the handler round-trips.
	gotTS, gotID, ok := parseListedCursor(listedCursor(ts, last))
	if !ok || !gotTS.Equal(ts.Truncate(time.Microsecond)) || gotID != last {
		t.Fatalf("cursor round trip: %v %v %v", gotTS, gotID, ok)
	}

	// Hidden videos drop out of the list (and its count).
	must(t, e.st.SetVideoStatus(ctx, "vid00000003", "hidden", "test"))
	if e.do("GET", "/v1/me/saved-videos", alice, nil, &page); fmt.Sprint(page.ids()) != "[vid00000002]" || *page.Total != 1 {
		t.Fatalf("hidden video listed: %+v", page)
	}

	// A guest's saved videos move into the account on merge.
	const guest = "dev:anon-sv"
	e.do("PUT", "/v1/videos/vid00000001/save", guest, nil, nil)
	if code := e.do("POST", "/v1/me/merge", "dev:carol", map[string]any{"guest_token": guest}, nil); code != 204 && code != 200 {
		t.Fatalf("merge: %d", code)
	}
	if e.do("GET", "/v1/me/saved-videos", "dev:carol", nil, &page); fmt.Sprint(page.ids()) != "[vid00000001]" {
		t.Fatalf("merged saves: %+v", page)
	}
}

func TestWatchHistoryAndTime(t *testing.T) {
	e := setup(t)
	const alice = "dev:alice"
	var page listedResp
	if code := e.do("GET", "/v1/me/history", alice, nil, &page); code != 200 || len(page.Items) != 0 {
		t.Fatalf("empty history: %d %+v", code, page)
	}
	tz := 420 // UTC+7
	put := func(id string, pos, delta float64, tzOff *int) int {
		body := map[string]any{"position_sec": pos, "duration_sec": 300, "watched_delta_sec": delta}
		if tzOff != nil {
			body["tz_offset"] = *tzOff
		}
		return e.do("PUT", "/v1/videos/"+id+"/progress", alice, body, nil)
	}
	if code := put("vid00000001", 30, 30, &tz); code != 204 {
		t.Fatalf("progress: %d", code)
	}
	time.Sleep(2 * time.Millisecond)
	if code := put("vid00000002", 90, 90, &tz); code != 204 {
		t.Fatalf("progress: %d", code)
	}
	time.Sleep(2 * time.Millisecond)
	put("vid00000001", 60, 30, &tz)  // watched again: moves to the top
	put("vid00000003", 10, 120, nil) // an older app: no time zone, no chart sample
	bad := 2000
	if code := put("vid00000003", 10, 5, &bad); code != 400 {
		t.Fatalf("bad tz accepted: %d", code)
	}
	if code := e.do("GET", "/v1/me/history", alice, nil, &page); code != 200 ||
		fmt.Sprint(page.ids()) != "[vid00000003 vid00000001 vid00000002]" || page.Items[1].PositionSec != 60 {
		t.Fatalf("history: %d %+v", code, page)
	}

	var wt struct {
		Days []struct {
			Day      string `json:"day"`
			WatchSec int    `json:"watch_sec"`
		} `json:"days"`
	}
	if code := e.do("GET", "/v1/me/watch-time?days=7&tz_offset=420", alice, nil, &wt); code != 200 || len(wt.Days) != 7 {
		t.Fatalf("watch time: %d %+v", code, wt)
	}
	today := time.Now().UTC().Add(7 * time.Hour).Format(time.DateOnly)
	if last := wt.Days[6]; last.Day != today || last.WatchSec != 150 {
		t.Fatalf("today: %+v (want %s 150)", last, today)
	}
	for _, d := range wt.Days[:6] {
		if d.WatchSec != 0 {
			t.Fatalf("earlier day has time: %+v", wt.Days)
		}
	}
	// Streak totals reported by the app count too (the larger value wins per day).
	yesterday := time.Now().UTC().Add(7*time.Hour).AddDate(0, 0, -1).Format(time.DateOnly)
	if code := e.do("POST", "/v1/streak/activity", alice, map[string]any{"tz_offset": 420, "days": []map[string]any{
		{"day": yesterday, "watch_sec": 600}, {"day": today, "watch_sec": 100}}}, nil); code != 200 {
		t.Fatalf("activity: %d", code)
	}
	e.do("GET", "/v1/me/watch-time?tz_offset=420", alice, nil, &wt)
	if len(wt.Days) != 7 || wt.Days[5].WatchSec != 600 || wt.Days[6].WatchSec != 150 {
		t.Fatalf("merged with activity: %+v", wt.Days)
	}
	for _, q := range []string{"days=0", "days=63", "days=x", "tz_offset=9999"} {
		if code := e.do("GET", "/v1/me/watch-time?"+q, alice, nil, nil); code != 400 {
			t.Fatalf("%s: %d", q, code)
		}
	}
	if code := e.do("GET", "/v1/me/watch-time?days=62", alice, nil, &wt); code != 200 || len(wt.Days) != 62 {
		t.Fatalf("62 days: %d %d", code, len(wt.Days))
	}

	// A guest's minutes are added to the account's on merge.
	const guest = "dev:anon-wt"
	e.do("PUT", "/v1/videos/vid00000002/progress", guest, map[string]any{"position_sec": 5, "duration_sec": 300, "watched_delta_sec": 45, "tz_offset": 420}, nil)
	if code := e.do("POST", "/v1/me/merge", alice, map[string]any{"guest_token": guest}, nil); code != 204 && code != 200 {
		t.Fatalf("merge: %d", code)
	}
	e.do("GET", "/v1/me/watch-time?tz_offset=420", alice, nil, &wt)
	if wt.Days[6].WatchSec != 195 {
		t.Fatalf("merged minutes: %+v", wt.Days[6])
	}
}

func TestChannelWordsAndClips(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	const alice, ch = "dev:alice", "UCtest00000000000000000a"
	must(t, e.st.SaveDictEntry(ctx, store.DictEntry{Lemma: "budget", Lang: "vi", Meaning: "ngân sách; dự toán", Source: "curated", Quality: 2},
		[]string{"budget", "budgets"}))
	must(t, e.st.SaveDictEntry(ctx, store.DictEntry{Lemma: "commute", Lang: "vi", Meaning: "đi lại", Source: "curated", Quality: 2},
		[]string{"commute", "commuting"}))
	must(t, e.st.SaveDictEntry(ctx, store.DictEntry{Lemma: "weather", Lang: "vi", Meaning: "thời tiết", Source: "curated", Quality: 2}, []string{"weather"}))
	texts := []string{
		"Budgets matter. The budget for commuting is tight, the fare is high, and the weather is cold in London.",
		"My budget for rent is small. People in London say commuting costs too much. What a fare. Weather!",
		"A budget trip from London: we're commuting by bus, fare paid. Volcano volcano volcano volcano. Weather.",
	}
	for i, id := range []string{"vid00000001", "vid00000002", "vid00000003"} {
		cues, _ := json.Marshal([]map[string]any{{"i": 1, "s": 0, "e": 5, "t": texts[i]}})
		score := float32(1)
		// Re-storing the English track recounts the video's lemmas (trigger).
		must(t, e.st.SaveTrack(ctx, store.Track{VideoID: id, Lang: "en", Kind: "original", Source: "stt", ModelVersion: "t2",
			Cues: cues, CueCount: 1, QAScore: &score, QAIssues: json.RawMessage(`[]`), Status: "published"}))
	}
	var n int
	must(t, e.st.Pool.QueryRow(ctx, `SELECT n FROM video_lemmas WHERE video_id = 'vid00000001' AND lemma = 'budget'`).Scan(&n))
	if n != 2 {
		t.Fatalf("budget/budgets in video 1 counted %d", n)
	}
	must(t, e.st.RefreshLemmaDF(ctx))

	type wordsResp struct {
		Words []struct {
			Lemma   string `json:"lemma"`
			Meaning string `json:"meaning"`
		} `json:"words"`
	}
	words := func(token, q string) wordsResp {
		var out wordsResp
		if code := e.do("GET", "/v1/channels/"+ch+"/words"+q, token, nil, &out); code != 200 {
			t.Fatalf("words: %d", code)
		}
		return out
	}
	str := func(w wordsResp) string {
		s := ""
		for _, x := range w.Words {
			s += x.Lemma + "=" + x.Meaning + " "
		}
		return s
	}
	// A beginner (level 3) also gets everyday words; with a meaning first.
	e.do("PATCH", "/v1/me", alice, map[string]any{"level": 3}, nil)
	if got := str(words(alice, "")); got != "budget=ngân sách; dự toán commute=đi lại weather=thời tiết fare= " {
		t.Fatalf("beginner words: %q", got)
	}
	// From B1 the everyday word is left out; names, basic words and one video's topic never show.
	e.do("PATCH", "/v1/me", alice, map[string]any{"level": 6}, nil)
	if got := str(words(alice, "?limit=2")); got != "budget=ngân sách; dự toán commute=đi lại " {
		t.Fatalf("B1 words: %q", got)
	}
	var cached int
	must(t, e.st.Pool.QueryRow(ctx, `SELECT count(*) FROM channel_vocab WHERE channel_id = $1`, ch).Scan(&cached))
	if cached != 1 {
		t.Fatal("vocabulary not cached")
	}
	// The cache serves until the channel gets a new ready video.
	must(t, e.st.SaveDictEntry(ctx, store.DictEntry{Lemma: "rent", Lang: "vi", Meaning: "tiền thuê", Source: "curated", Quality: 2}, []string{"rent"}))
	_, err := e.st.Pool.Exec(ctx, `UPDATE channel_vocab SET words = '[{"lemma":"rent","score":1,"tier":3}]' WHERE channel_id = $1`, ch)
	must(t, err)
	if got := str(words(alice, "")); got != "rent=tiền thuê " {
		t.Fatalf("cache not used: %q", got)
	}
	_, err = e.st.Pool.Exec(ctx, `UPDATE videos SET ready_at = now() + interval '1 second' WHERE id = 'vid00000001'`)
	must(t, err)
	if got := str(words(alice, "?limit=12")); got != "budget=ngân sách; dự toán commute=đi lại fare= " {
		t.Fatalf("after a new video: %q", got)
	}
	for _, q := range []string{"?limit=0", "?limit=13", "?limit=x"} {
		if code := e.do("GET", "/v1/channels/"+ch+"/words"+q, alice, nil, nil); code != 400 {
			t.Fatalf("%s: %d", q, code)
		}
	}
	if code := e.do("GET", "/v1/channels/UCnope00000000000000000a/words", alice, nil, nil); code != 404 {
		t.Fatalf("unknown channel: %d", code)
	}

	// Lemma backfill: a video whose counts are missing gets them; the job then finishes.
	_, err = e.st.Pool.Exec(ctx, `DELETE FROM video_lemmas WHERE video_id = 'vid00000002'`)
	must(t, err)
	_, err = e.st.Pool.Exec(ctx, `UPDATE maintenance_jobs SET cursor = '', done_at = NULL WHERE job = $1`, store.VideoLemmasBackfill)
	must(t, err)
	counted, done, err := e.st.BackfillVideoLemmas(ctx, 2)
	must(t, err)
	if counted != 1 || done {
		t.Fatalf("first batch: counted %d done %v", counted, done)
	}
	if counted, done, err = e.st.BackfillVideoLemmas(ctx, 2); err != nil || counted != 0 || !done {
		t.Fatalf("second batch: %d %v %v", counted, done, err)
	}
	if counted, done, err = e.st.BackfillVideoLemmas(ctx, 2); err != nil || counted != 0 || !done {
		t.Fatalf("after done: %d %v %v", counted, done, err)
	}
	must(t, e.st.Pool.QueryRow(ctx, `SELECT count(*) FROM video_lemmas WHERE video_id = 'vid00000002'`).Scan(&n))
	if n == 0 {
		t.Fatal("backfill did not count video 2")
	}
	must(t, e.st.Pool.QueryRow(ctx, `SELECT videos FROM lemma_df WHERE lemma = 'budget'`).Scan(&n))
	if n != 3 {
		t.Fatalf("lemma_df budget = %d", n)
	}

	// Learner count on the channel page.
	e.do("PUT", "/v1/channels/"+ch+"/follow", "dev:bob", nil, nil)
	var page struct {
		LearnerCount int `json:"learner_count"`
	}
	if code := e.do("GET", "/v1/channels/"+ch, alice, nil, &page); code != 200 || page.LearnerCount != 1 {
		t.Fatalf("learners: %d %+v", code, page)
	}

	// Clips tab: newest video first, each video's clips in order, paged.
	seedClips(t, e.st)
	var all []clipItem
	cursor := ""
	for pages := 0; pages < 5; pages++ {
		var p struct {
			Items      []clipItem `json:"items"`
			NextCursor string     `json:"next_cursor"`
		}
		path := "/v1/channels/" + ch + "/clips"
		if cursor != "" {
			path += "?cursor=" + cursor
		}
		if code := e.do("GET", path, alice, nil, &p); code != 200 {
			t.Fatalf("clips: %d", code)
		}
		all = append(all, p.Items...)
		if cursor = p.NextCursor; cursor == "" {
			break
		}
	}
	if len(all) != 15 || all[0].VideoID != "vid00000001" || all[14].VideoID != "vid00000003" {
		t.Fatalf("channel clips: %d %+v", len(all), all)
	}
	seen := map[string]bool{}
	for _, c := range all {
		if seen[c.ID] {
			t.Fatalf("clip %s repeated", c.ID)
		}
		seen[c.ID] = true
	}
	if code := e.do("GET", "/v1/channels/"+ch+"/clips?cursor=bad", alice, nil, nil); code != 400 {
		t.Fatalf("bad cursor: %d", code)
	}
}

// QA round 4 #7: a brand capitalised inside sentences ("Apple" on a tech channel) is
// a name, not the dictionary's common word; lower-case use (the fruit) still counts.
func TestChannelWordsSkipBrands(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	must(t, e.st.SaveDictEntry(ctx, store.DictEntry{Lemma: "apple", Lang: "vi", Meaning: "quả táo", Source: "curated", Quality: 2},
		[]string{"apple", "apples"}))
	must(t, e.st.SaveDictEntry(ctx, store.DictEntry{Lemma: "budget", Lang: "vi", Meaning: "ngân sách", Source: "curated", Quality: 2},
		[]string{"budget", "budgets"}))
	save := func(id string, lines ...string) {
		var cues []map[string]any
		for i, l := range lines {
			cues = append(cues, map[string]any{"i": i + 1, "s": i * 5, "e": i*5 + 4, "t": l})
		}
		raw, _ := json.Marshal(cues)
		score := float32(1)
		must(t, e.st.SaveTrack(ctx, store.Track{VideoID: id, Lang: "en", Kind: "original", Source: "stt", ModelVersion: "t2",
			Cues: raw, CueCount: len(cues), QAScore: &score, QAIssues: json.RawMessage(`[]`), Status: "published"}))
	}
	save("vid00000001", "The new phone from Apple is here.", "Apple says it is fast. I like what Apple did.", "Our BUDGET is small. We set a budget.")
	save("vid00000002", "Apples are sweet.", "Cut the apple in half. Add two apples and one Apple.")
	counts := func(id string) map[string]int {
		rows, err := e.st.Pool.Query(ctx, `SELECT lemma, n FROM video_lemmas WHERE video_id = $1`, id)
		must(t, err)
		out := map[string]int{}
		for rows.Next() {
			var l string
			var n int
			must(t, rows.Scan(&l, &n))
			out[l] = n
		}
		return out
	}
	tech, food := counts("vid00000001"), counts("vid00000002")
	if tech["Apple"] != 3 || tech["apple"] != 0 {
		t.Fatalf("tech video: Apple %d, apple %d", tech["Apple"], tech["apple"])
	}
	if tech["budget"] != 2 {
		t.Fatalf("words in capitals are not names: budget %d", tech["budget"])
	}
	if food["apple"] != 4 || food["Apple"] != 0 {
		t.Fatalf("food video: apple %d, Apple %d", food["apple"], food["Apple"])
	}
}
