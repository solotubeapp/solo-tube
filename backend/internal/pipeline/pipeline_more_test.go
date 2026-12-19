package pipeline

import (
	"encoding/json"

	"context"
	"errors"
	"github.com/hibiken/asynq"
	"strings"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/segment"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/testutil"
	"github.com/solotubeapp/solo-tube/backend/internal/translate"
)

func TestIngestVideos(t *testing.T) {
	r := newRig(t)
	ctx := context.Background()
	now := time.Now()
	// Unknown channel and empty lists: nothing to do, no API call.
	if n, err := r.p.IngestVideos(ctx, chA, []string{"x"}); n != 0 || err != nil {
		t.Fatalf("unknown channel: %d %v", n, err)
	}
	if n, err := r.p.IngestVideos(ctx, chA, nil); n != 0 || err != nil {
		t.Fatalf("no ids: %d %v", n, err)
	}
	r.addChannel(chA, true)
	testutil.SeedCatalog(t, r.env.Store)
	r.yt.Videos["fresh000001"] = testutil.YTVideo{ID: "fresh000001", ChannelID: chA, Title: "New", PublishedAt: now.Add(-time.Hour)}
	r.yt.Videos["old00000001"] = testutil.YTVideo{ID: "old00000001", ChannelID: chA, Title: "Old", PublishedAt: now.AddDate(0, -1, 0)}
	r.yt.Videos["kids0000001"] = testutil.YTVideo{ID: "kids0000001", ChannelID: chA, Title: "Short", PublishedAt: now, Duration: "PT20S"}
	r.yt.Videos["other000001"] = testutil.YTVideo{ID: "other000001", ChannelID: "UCother", Title: "Other channel", PublishedAt: now}

	n, err := r.p.IngestVideos(ctx, chA, []string{"fresh000001", "old00000001", "kids0000001", "other000001", "vid00000001"})
	testutil.Must(t, err)
	if n != 1 {
		t.Fatalf("queued %d, want 1", n)
	}
	for id, want := range map[string]string{"fresh000001": "queued_audio", "old00000001": "discovered", "kids0000001": "rejected"} {
		if st, _ := r.status(id); st != want {
			t.Errorf("%s: %s, want %s", id, st, want)
		}
	}
	var other int
	testutil.Must(t, r.env.Pool.QueryRow(ctx, `SELECT count(*) FROM videos WHERE id = 'other000001'`).Scan(&other))
	if other != 0 {
		t.Fatal("a feed added another channel's video")
	}
	// Only known ids: no API call.
	hits := r.yt.Hits("videos")
	if n, err := r.p.IngestVideos(ctx, chA, []string{"vid00000001", "fresh000001"}); n != 0 || err != nil || r.yt.Hits("videos") != hits {
		t.Fatalf("known ids: %d %v (api calls %d -> %d)", n, err, hits, r.yt.Hits("videos"))
	}
	// A paused channel ignores its feed.
	_, err = r.env.Pool.Exec(ctx, `UPDATE channels SET status = 'paused' WHERE id = $1`, chA)
	testutil.Must(t, err)
	if n, err := r.p.IngestVideos(ctx, chA, []string{"brandnew001"}); n != 0 || err != nil {
		t.Fatalf("paused channel: %d %v", n, err)
	}
	_, err = r.env.Pool.Exec(ctx, `UPDATE channels SET status = 'active' WHERE id = $1`, chA)
	testutil.Must(t, err)

	// API failure.
	r.yt.Fail = map[string]int{"videos": 500}
	if _, err := r.p.IngestVideos(ctx, chA, []string{"brandnew001"}); err == nil {
		t.Fatal("API failure ignored")
	}
	r.yt.Fail = nil
	// Queueing fails (the status check refuses queued_audio) after the insert.
	r.yt.Videos["brandnew001"] = testutil.YTVideo{ID: "brandnew001", ChannelID: chA, PublishedAt: now}
	_, err = r.env.Pool.Exec(ctx, `ALTER TABLE videos ADD CONSTRAINT no_queue CHECK (status <> 'queued_audio') NOT VALID`)
	testutil.Must(t, err)
	if _, err := r.p.IngestVideos(ctx, chA, []string{"brandnew001"}); err == nil {
		t.Fatal("queue failure ignored")
	}
	// The same in a crawl of an already-crawled channel.
	r.yt.Channels[chA] = testutil.YTChannel{ID: chA, Title: "T", Uploads: "UUa"}
	r.yt.Videos["brandnew002"] = testutil.YTVideo{ID: "brandnew002", ChannelID: chA, PublishedAt: now}
	r.yt.Playlists["UUa"] = []string{"brandnew002"}
	if err := r.p.CrawlChannel(ctx, chA, false); err == nil {
		t.Fatal("crawl ignored a queue failure")
	}
	// Insert failures and lookup failures.
	_, err = r.env.Pool.Exec(ctx, `ALTER TABLE videos ADD CONSTRAINT no_new CHECK (title = 'never') NOT VALID`)
	testutil.Must(t, err)
	r.yt.Videos["brandnew003"] = testutil.YTVideo{ID: "brandnew003", ChannelID: chA, PublishedAt: now}
	if _, err := r.p.IngestVideos(ctx, chA, []string{"brandnew003"}); err == nil {
		t.Fatal("insert failure ignored")
	}
	_, err = r.env.Pool.Exec(ctx, `DROP TABLE videos CASCADE`)
	testutil.Must(t, err)
	if _, err := r.p.IngestVideos(ctx, chA, []string{"brandnew003"}); err == nil {
		t.Fatal("lookup failure ignored")
	}
	_, err = r.env.Pool.Exec(ctx, `DROP TABLE channels CASCADE`)
	testutil.Must(t, err)
	if _, err := r.p.IngestVideos(ctx, chA, []string{"brandnew003"}); err == nil || errors.Is(err, store.ErrNotFound) {
		t.Fatalf("channel lookup failure: %v", err)
	}
	if err := r.p.handleCrawlAll(ctx, nil); err == nil {
		t.Fatal("crawl all without channels table")
	}
}

func TestMaintenanceBackfillsAndPauses(t *testing.T) {
	r := newRig(t)
	ctx := context.Background()
	testutil.SeedCatalog(t, r.env.Store)
	r.p.Cfg.EventsRetentionDays, r.p.Cfg.RecRequestsRetentionDays = 30, 30
	exec := func(sql string, args ...any) {
		t.Helper()
		_, err := r.env.Pool.Exec(ctx, sql, args...)
		testutil.Must(t, err)
	}
	// Work for every step: an idle Premium device, an expired partition, and videos
	// whose search documents and lemma counts predate the features.
	exec(`INSERT INTO users (id, firebase_uid) VALUES ('00000000-0000-0000-0000-000000000001', 'u1')`)
	exec(`INSERT INTO user_devices (user_id, device_id, premium_at, last_seen_at)
	      VALUES ('00000000-0000-0000-0000-000000000001', 'd1', now() - interval '100 days', now() - interval '100 days')`)
	exec(`CREATE TABLE events_old_test PARTITION OF events FOR VALUES FROM ('2001-01-01') TO ('2001-02-01')`)
	exec(`DELETE FROM video_search`)
	exec(`DELETE FROM video_lemmas`)
	exec(`UPDATE maintenance_jobs SET cursor = '', done_at = NULL`)

	testutil.Must(t, r.p.RunMaintenance(ctx, 0))

	var premium *time.Time
	testutil.Must(t, r.env.Pool.QueryRow(ctx, `SELECT premium_at FROM user_devices WHERE device_id = 'd1'`).Scan(&premium))
	if premium != nil {
		t.Fatal("idle device kept its Premium slot")
	}
	var n int
	testutil.Must(t, r.env.Pool.QueryRow(ctx, `SELECT count(*) FROM pg_class WHERE relname = 'events_old_test'`).Scan(&n))
	if n != 0 {
		t.Fatal("expired partition kept")
	}
	testutil.Must(t, r.env.Pool.QueryRow(ctx, `SELECT count(*) FROM video_search`).Scan(&n))
	if n != 3 {
		t.Fatalf("search documents %d, want 3", n)
	}
	testutil.Must(t, r.env.Pool.QueryRow(ctx, `SELECT count(DISTINCT video_id) FROM video_lemmas`).Scan(&n))
	if n != 3 {
		t.Fatalf("videos with lemma counts %d, want 3", n)
	}

	// More videos than one batch: with no budget left the backfills pause after one batch.
	exec(`INSERT INTO videos (id, channel_id, title, published_at, duration_sec, status)
	      SELECT 'bulk' || lpad(g::text, 7, '0'), $1, 't', now(), 100, 'discovered' FROM generate_series(1, 450) g`, testutil.ChannelID)
	exec(`UPDATE maintenance_jobs SET cursor = '', done_at = NULL`)
	testutil.Must(t, r.p.RunMaintenance(ctx, time.Nanosecond))
	var cursor string
	var doneAt *time.Time
	testutil.Must(t, r.env.Pool.QueryRow(ctx, `SELECT cursor, done_at FROM maintenance_jobs WHERE job = $1`, store.VideoSearchBackfill).Scan(&cursor, &doneAt))
	if doneAt != nil || cursor == "" {
		t.Fatalf("search backfill did not pause: cursor %q done %v", cursor, doneAt)
	}
	// Without a budget it runs to the end.
	testutil.Must(t, r.p.RunMaintenance(ctx, 0))
	testutil.Must(t, r.env.Pool.QueryRow(ctx, `SELECT done_at FROM maintenance_jobs WHERE job = $1`, store.VideoSearchBackfill).Scan(&doneAt))
	if doneAt == nil {
		t.Fatal("search backfill not finished")
	}

	// A failing lemma backfill or search backfill stops the run.
	exec(`UPDATE maintenance_jobs SET cursor = '', done_at = NULL`)
	exec(`ALTER TABLE video_lemmas RENAME TO video_lemmas_gone`)
	if err := r.p.RunMaintenance(ctx, 0); err == nil {
		t.Fatal("lemma backfill failure ignored")
	}
	exec(`ALTER TABLE video_lemmas_gone RENAME TO video_lemmas`)
	exec(`UPDATE maintenance_jobs SET done_at = now() WHERE job = $1`, store.VideoLemmasBackfill)
	exec(`ALTER TABLE video_search RENAME TO video_search_gone`)
	if err := r.p.RunMaintenance(ctx, 0); err == nil {
		t.Fatal("search backfill failure ignored")
	}
	exec(`ALTER TABLE video_search_gone RENAME TO video_search`)
	// Device removal pruning, partition creation and partition index failures.
	exec(`ALTER TABLE device_removals RENAME TO device_removals_gone`)
	if err := r.p.RunMaintenance(ctx, 0); err == nil {
		t.Fatal("device removal pruning failure ignored")
	}
	exec(`ALTER TABLE device_removals_gone RENAME TO device_removals`)
	exec(`ALTER TABLE rec_requests RENAME TO rec_requests_gone`)
	if err := r.p.RunMaintenance(ctx, 0); err == nil {
		t.Fatal("partition failure ignored")
	}
	exec(`ALTER TABLE rec_requests_gone RENAME TO rec_requests`)
	exec(`DROP FUNCTION ensure_monthly_partitions CASCADE`)
	if err := r.p.handleSweep(ctx, nil); err == nil {
		t.Fatal("sweep ignored a partition failure")
	}
}

func TestMaintenanceInviteRewardsSettled(t *testing.T) {
	r := newRig(t)
	ctx := context.Background()
	// A redemption past its window whose friend never used the app lapses.
	_, err := r.env.Pool.Exec(ctx, `
		INSERT INTO users (id, firebase_uid) VALUES ('00000000-0000-0000-0000-00000000000a', 'inviter'), ('00000000-0000-0000-0000-00000000000b', 'friend');
		INSERT INTO referral_redemptions (invitee_id, inviter_id, code, invitee_bonus, inviter_bonus, created_at)
		VALUES ('00000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-00000000000a', 'ABCDEFGH', 5, 5, now() - interval '400 days')`)
	testutil.Must(t, err)
	testutil.Must(t, r.p.referralUpkeep(ctx, time.Now()))
	var bonus int
	testutil.Must(t, r.env.Pool.QueryRow(ctx, `SELECT inviter_bonus FROM referral_redemptions`).Scan(&bonus))
	if bonus != 0 {
		t.Fatalf("lapsed reward kept bonus %d", bonus)
	}
	// IP hash pruning failure (the column is gone).
	_, err = r.env.Pool.Exec(ctx, `ALTER TABLE referral_redemptions DROP COLUMN ip_hash CASCADE`)
	testutil.Must(t, err)
	if err := r.p.referralUpkeep(ctx, time.Now()); err == nil {
		t.Fatal("IP pruning failure ignored")
	}
}

func TestAnalyzeClampsAndTrims(t *testing.T) {
	fake := &testutil.LLM{Handle: func(llm.Request) (llm.Response, error) {
		return llm.Response{Text: `{"topics":[],"tags":[],"level":42,"why":""}`, Model: "fake"}, nil
	}}
	p := &Pipeline{LLM: fake}
	var cues []segment.Cue
	for i := 1; i <= 400; i++ {
		cues = append(cues, segment.Cue{ID: i, Start: float64(i * 2), End: float64(i*2 + 2), Text: "This is a fairly ordinary line of speech."})
	}
	topic := int16(5)
	a, _, err := p.Analyze(context.Background(), store.VideoForPipeline{Title: "T", DefaultTopicID: &topic}, cues)
	testutil.Must(t, err)
	// An out-of-range level falls back to 5 (then the speaking rate nudges it).
	if a.Level < 4 || a.Level > 6 {
		t.Fatalf("level %v", a.Level)
	}
	if a.Topics[5] != 1 {
		t.Fatalf("default topic not used: %v", a.Topics)
	}
	reqs := fake.Requests("You label English videos")
	if len(reqs) != 1 || len(reqs[0].Prompt) > 9500 {
		t.Fatalf("transcript sample not capped: %d chars", len(reqs[0].Prompt))
	}
}

func TestQAOriginalFlagsBadCuts(t *testing.T) {
	long := strings.Repeat("word ", 30)
	cues := []segment.Cue{
		{ID: 1, Start: 0, End: 9, Text: long},       // too long, too slow
		{ID: 2, Start: 8, End: 9.2, Text: long},     // overlaps, too fast to read
		{ID: 3, Start: 10, End: 11, Text: "Fine."},  //
		{ID: 4, Start: 11, End: 11.5, Text: long},   // too fast
		{ID: 5, Start: 12, End: 13, Text: "Okay."},  //
		{ID: 6, Start: 13, End: 14, Text: "Right."}, //
	}
	segs := []segment.Segment{
		{Text: "music", NoSpeechProb: 0.95, AvgLogprob: -2},
		{Text: "la la", NoSpeechProb: 0.9, AvgLogprob: -1.5},
		{Text: "hello there", AvgLogprob: -0.2},
	}
	r := QAOriginal(cues, segs)
	codes := map[string]bool{}
	for _, i := range r.Issues {
		codes[i.Code] = true
	}
	for _, want := range []string{"cue_too_long", "cue_too_slow", "cue_overlap", "reading_speed", "stt_low_confidence", "stt_low_confidence_segments", "stt_no_speech"} {
		if !codes[want] {
			t.Errorf("missing issue %s in %+v", want, r.Issues)
		}
	}
	if r.Publish || r.Score != 0 {
		t.Fatalf("bad track publishable: %+v", r)
	}
}

func TestQATranslationFlagsLongLinesAndEditorFixes(t *testing.T) {
	cues := []segment.Cue{{ID: 1, Text: "Hi."}, {ID: 2, Text: "Yes."}, {ID: 3, Text: "Go home"}}
	res := translate.Result{
		Lines: []translate.Line{{ID: 1, Text: strings.Repeat("rất dài ", 10)}, {ID: 2, Text: "Vâng."}, {ID: 3, Text: "Về nhà"}},
		Fixes: []translate.Fix{{ID: 1}, {ID: 2}},
	}
	r := QATranslation(cues, res)
	codes := map[string]bool{}
	for _, i := range r.Issues {
		codes[i.Code] = true
	}
	if !codes["translation_too_long"] || !codes["many_editor_fixes"] {
		t.Fatalf("issues %+v", r.Issues)
	}
	// Short lines are never "untranslated" (too few words to tell).
	if codes["untranslated"] {
		t.Fatalf("short line flagged untranslated: %+v", r.Issues)
	}
}

func TestValidateClipsLimitsAndSentenceStarts(t *testing.T) {
	cues := clipCues()
	// Seven valid, non-overlapping clips of 3 sentences... only MaxClipsPerVid are kept.
	var picks []ClipPick
	for first := 1; first+5 <= 24; first += 6 {
		picks = append(picks, ClipPick{First: first, Last: first + 5, Title: "c", Score: 0.5})
	}
	// cues are 5 s each: 4 clips of 30 s fit; add more from a longer copy.
	more := append([]segment.Cue{}, cues...)
	for i := 25; i <= 48; i++ {
		c := cues[(i-1)%24]
		c.ID, c.Start, c.End = i, float64(i-1)*5, float64(i)*5
		more = append(more, c)
	}
	for first := 25; first+5 <= 48; first += 6 {
		picks = append(picks, ClipPick{First: first, Last: first + 5, Title: "c", Score: 0.4})
	}
	got, rej := ValidateClips(more, picks)
	if len(got) != MaxClipsPerVid {
		t.Fatalf("kept %d, want %d", len(got), MaxClipsPerVid)
	}
	over := 0
	for _, r := range rej {
		if strings.HasPrefix(r.Reason, "over the per-video limit") {
			over++
		}
	}
	if over != len(picks)-MaxClipsPerVid {
		t.Fatalf("rejections %+v", rej)
	}
	// A clip whose first cue follows a sentence end but starts in lower case.
	odd := clipCues()
	odd[3].Text = "and then"
	if got, rej := ValidateClips(odd, []ClipPick{{First: 4, Last: 9, Title: "x", Score: 1}}); len(got) != 0 || !strings.HasPrefix(rej[0].Reason, "starts mid-sentence") {
		t.Fatalf("mid-sentence start kept: %+v %+v", got, rej)
	}
}

func TestTrim(t *testing.T) {
	if trim("abcdef", 3) != "abc" || trim("ab", 3) != "ab" {
		t.Fatal("trim")
	}
}

// Database failures at each step of processing, crawling and clip picking surface as
// errors (the task is retried) instead of being dropped.
func TestPipelineStoreFailures(t *testing.T) {
	r := newRig(t)
	ctx := context.Background()
	exec := func(sql string) {
		t.Helper()
		_, err := r.env.Pool.Exec(ctx, sql)
		testutil.Must(t, err)
	}
	r.addChannel(chA, true)
	w, s := transcript(speech...)

	// Clip picking: the track, the video and the clip table.
	testutil.SeedCatalog(t, r.env.Store)
	cues := clipCues()
	b, _ := json.Marshal(cues)
	score := float32(1)
	testutil.Must(t, r.env.Store.SaveTrack(ctx, store.Track{VideoID: "vid00000003", Lang: "en", Kind: "original", Source: "stt",
		ModelVersion: "t", Cues: b, CueCount: len(cues), QAScore: &score, QAIssues: json.RawMessage(`[]`), Status: "published"}))
	r.llm.Handle = func(llm.Request) (llm.Response, error) {
		return llm.Response{Text: `{"clips":[{"first":1,"last":6,"title":"First","score":0.9}]}`, Model: "fake"}, nil
	}
	exec(`ALTER TABLE clips RENAME TO clips_gone`)
	if err := r.p.ProcessClips(ctx, "vid00000003"); err == nil {
		t.Error("clip table failure ignored")
	}
	exec(`ALTER TABLE clips_gone RENAME TO clips`)
	r.llm.Handle = testutil.Answer

	// Processing: publishing fails, but the lease is released; the clip enqueue failing
	// after a successful publish only logs.
	r.addTranscribed("pubfail0001", w, s)
	exec(`ALTER TABLE subtitle_tracks ADD CONSTRAINT no_tracks CHECK (video_id <> 'pubfail0001') NOT VALID`)
	if err := r.p.ProcessVideo(ctx, "pubfail0001"); err == nil {
		t.Error("publish failure ignored")
	}
	ropt, _ := asynq.ParseRedisURI(r.env.RedisURL)
	closed := asynq.NewClient(ropt)
	closed.Close()
	r.p.Queue = closed
	r.addTranscribed("clipq000001", w, s)
	testutil.Must(t, r.p.ProcessVideo(ctx, "clipq000001"))
	if st, _ := r.status("clipq000001"); st != "ready" {
		t.Errorf("clip enqueue failure blocked publishing: %s", st)
	}

	// Exhausted audio jobs cannot be failed.
	_, err := r.env.Store.UpsertVideoMeta(ctx, store.VideoMeta{ID: "exhaust0001", ChannelID: chA, Title: "E", PublishedAt: time.Now()}, "queued_audio", "")
	testutil.Must(t, err)
	exec(`UPDATE videos SET attempts = 9 WHERE id = 'exhaust0001'`)
	exec(`ALTER TABLE videos ADD CONSTRAINT no_failed CHECK (status <> 'failed') NOT VALID`)
	if err := r.p.handleSweep(ctx, nil); err == nil {
		t.Error("audio job failure ignored")
	}

	// Crawl: the channel cannot be updated; the backfill cannot queue.
	r.yt.Channels[chA] = testutil.YTChannel{ID: chA, Title: "Renamed", Uploads: "UUa"}
	r.yt.Playlists["UUa"] = []string{"crawl000001"}
	r.yt.Videos["crawl000001"] = testutil.YTVideo{ID: "crawl000001", ChannelID: chA, PublishedAt: time.Now().AddDate(0, -1, 0)}
	exec(`ALTER TABLE channels ADD CONSTRAINT no_rename CHECK (title <> 'Renamed') NOT VALID`)
	if err := r.p.CrawlChannel(ctx, chA, true); err == nil {
		t.Error("channel update failure ignored")
	}
	exec(`ALTER TABLE channels DROP CONSTRAINT no_rename`)
	exec(`ALTER TABLE videos ADD CONSTRAINT no_queue CHECK (status <> 'queued_audio') NOT VALID`)
	if err := r.p.CrawlChannel(ctx, chA, true); err == nil {
		t.Error("backfill failure ignored")
	}

	// Metadata refresh: the stale list cannot be read.
	exec(`ALTER TABLE videos DROP COLUMN metadata_refreshed_at CASCADE`)
	if err := r.p.RefreshStaleMetadata(ctx); err == nil {
		t.Error("stale list failure ignored")
	}

	// Processing: the video's channel cannot be read after the claim.
	r2 := newRig(t)
	r2.addChannel(chA, true)
	r2.addTranscribed("nochan00001", w, s)
	_, err = r2.env.Pool.Exec(ctx, `ALTER TABLE channels RENAME TO channels_gone`)
	testutil.Must(t, err)
	if err := r2.p.ProcessVideo(ctx, "nochan00001"); err == nil {
		t.Error("video load failure ignored")
	}
	if err := r2.p.ProcessClips(ctx, "nochan00001"); err == nil {
		t.Error("clip video load failure ignored")
	}
	_, err = r2.env.Pool.Exec(ctx, `ALTER TABLE subtitle_tracks RENAME TO tracks_gone`)
	testutil.Must(t, err)
	if err := r2.p.ProcessClips(ctx, "nochan00001"); err == nil || errors.Is(err, asynq.SkipRetry) {
		t.Errorf("track load failure: %v", err)
	}
	_, err = r2.env.Pool.Exec(ctx, `DROP TABLE videos CASCADE`)
	testutil.Must(t, err)
	if err := r2.p.ProcessVideo(ctx, "nochan00001"); err == nil {
		t.Error("claim failure ignored")
	}
}

func TestCatalogUpkeepTasksSucceed(t *testing.T) {
	r := newRig(t)
	mux := asynq.NewServeMux()
	r.p.RegisterCatalogUpkeep(mux)
	testutil.Must(t, mux.ProcessTask(context.Background(), asynq.NewTask(TaskRefreshMetadata, nil)))
	_, err := r.env.Pool.Exec(context.Background(), `DROP TABLE maintenance_jobs CASCADE`)
	testutil.Must(t, err)
	if err := r.p.RunMaintenance(context.Background(), 0); err == nil {
		t.Fatal("maintenance without its job table succeeded")
	}
}
