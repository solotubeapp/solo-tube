package httpapi

import (
	"context"
	"testing"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// cloneVideos adds n ready copies of vid00000001 named <prefix>000001...
func (e *env) cloneVideos(prefix string, n int) {
	e.t.Helper()
	e.exec(`INSERT INTO videos SELECT (jsonb_populate_record(v, jsonb_build_object('id', $1 || lpad(g::text, 11 - length($1), '0')))).*
		FROM videos v, generate_series(1, $2) g WHERE v.id = 'vid00000001'`, prefix, n)
}

// A long saved list pages by cursor; the first page counts every saved video.
func TestSavedVideosPaging(t *testing.T) {
	e := setup(t)
	const tok = "dev:savedpages"
	user := e.userID(tok)
	e.cloneVideos("sav", 23)
	e.exec(`INSERT INTO saved_videos (user_id, video_id, saved_at)
		SELECT $1, id, now() - (row_number() OVER (ORDER BY id)) * interval '1 second' FROM videos WHERE id LIKE 'sav%'`, user)
	var p1, p2 listedResp
	if code := e.do("GET", "/v1/me/saved-videos", tok, nil, &p1); code != 200 || len(p1.Items) != pageSize || p1.NextCursor == "" ||
		p1.Total == nil || *p1.Total != 23 {
		t.Fatalf("page 1: %d %d items %q %v", code, len(p1.Items), p1.NextCursor, p1.Total)
	}
	if code := e.do("GET", "/v1/me/saved-videos?cursor="+p1.NextCursor, tok, nil, &p2); code != 200 || len(p2.Items) != 3 ||
		p2.NextCursor != "" || p2.Total != nil {
		t.Fatalf("page 2: %d %+v", code, p2)
	}
	// The count failing fails the first page (a wrong total would show on Profile).
	restore := e.failQuery("saved_videos", "%count(*) FROM saved_videos%")
	if code, _, b := e.raw("GET", "/v1/me/saved-videos", tok, "", nil); code != 500 || errCode(b) != "internal" {
		t.Fatalf("count down: %d %s", code, b)
	}
	restore()
	if code := e.do("GET", "/v1/me/saved-videos", tok, nil, nil); code != 200 {
		t.Fatalf("restored: %d", code)
	}
}

func TestProfileBadIDs(t *testing.T) {
	e := setup(t)
	for _, c := range []struct{ method, path, code string }{
		{"PUT", "/v1/videos/bad/save", "bad_video_id"},
		{"DELETE", "/v1/videos/bad/save", "bad_video_id"},
		{"GET", "/v1/channels/bad/clips", "bad_channel_id"},
		{"GET", "/v1/channels/bad/words", "bad_channel_id"},
	} {
		if code, _, b := e.raw(c.method, c.path, "dev:badids", "", nil); code != 400 || errCode(b) != c.code {
			t.Errorf("%s %s: %d %s", c.method, c.path, code, b)
		}
	}
}

func TestChannelWordsEdges(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	const tok = "dev:chwords"
	for _, l := range []string{"budget", "commute", "weather", "fare"} {
		must(t, e.st.SaveDictEntry(ctx, store.DictEntry{Lemma: l, Lang: "vi", Meaning: "nghĩa " + l, Source: "curated", Quality: 2}, []string{l}))
	}
	cues := `[{"i":1,"s":0,"e":5,"t":"The budget for commuting is tight, the fare is high, and the weather is cold. Budget, fare, weather, commute."}]`
	for _, id := range []string{"vid00000001", "vid00000002", "vid00000003"} {
		e.exec(`UPDATE subtitle_tracks SET cues = $2::jsonb WHERE video_id = $1 AND lang = 'en'`, id, cues)
	}
	must(t, e.st.RefreshLemmaDF(ctx))
	e.do("PATCH", "/v1/me", tok, map[string]any{"level": 3}, nil)
	path := "/v1/channels/" + testChannel + "/words"

	// One word asked for: only the first few candidates are looked up.
	var out struct {
		Words []ChannelWord `json:"words"`
	}
	if code := e.do("GET", path+"?limit=1", tok, nil, &out); code != 200 || len(out.Words) != 1 || out.Words[0].Meaning == "" {
		t.Fatalf("limit 1: %d %+v", code, out)
	}
	// A learner without a native language reads Vietnamese meanings.
	e.exec(`UPDATE users SET native_lang = '' WHERE firebase_uid = $1`, tok)
	if code := e.do("GET", path+"?limit=1", tok, nil, &out); code != 200 || len(out.Words) != 1 || out.Words[0].Meaning != "nghĩa "+out.Words[0].Lemma {
		t.Fatalf("no native language: %d %+v", code, out)
	}

	restore := e.failQuery("dictionary_entries", "%SELECT lemma, meaning FROM dictionary_entries%")
	if code, _, b := e.raw("GET", path, tok, "", nil); code != 500 || errCode(b) != "internal" {
		t.Fatalf("meanings down: %d %s", code, b)
	}
	restore()
	e.exec(`ALTER TABLE channel_vocab RENAME TO channel_vocab_gone`)
	if code, _, b := e.raw("GET", path, tok, "", nil); code != 500 || errCode(b) != "internal" {
		t.Fatalf("vocab down: %d %s", code, b)
	}
}

// The learner count on a channel page is cached, and left at 0 when it cannot be read.
func TestChannelLearnerCount(t *testing.T) {
	e := setup(t)
	const tok = "dev:learners"
	var ch struct {
		Learners int64 `json:"learner_count"`
	}
	e.do("PUT", "/v1/channels/"+testChannel+"/follow", tok, nil, nil)
	if code := e.do("GET", "/v1/channels/"+testChannel, tok, nil, &ch); code != 200 || ch.Learners != 1 {
		t.Fatalf("count: %d %+v", code, ch)
	}
	e.do("PUT", "/v1/channels/"+testChannel+"/follow", "dev:learner2", nil, nil)
	if code := e.do("GET", "/v1/channels/"+testChannel, tok, nil, &ch); code != 200 || ch.Learners != 1 {
		t.Fatalf("cached count: %d %+v", code, ch)
	}
	e.rdb.FlushDB(context.Background())
	restore := e.failQuery("follows", "%count(*) FROM follows WHERE channel_id%")
	defer restore()
	ch.Learners = -1 // 0 is left out of the answer
	if code := e.do("GET", "/v1/channels/"+testChannel, tok, nil, &ch); code != 200 || ch.Learners != -1 {
		t.Fatalf("count down: %d %+v", code, ch)
	}
}
