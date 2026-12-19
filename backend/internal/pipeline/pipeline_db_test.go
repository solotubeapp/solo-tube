package pipeline

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"strings"
	"testing"
	"time"

	"github.com/hibiken/asynq"

	"github.com/solotubeapp/solo-tube/backend/internal/config"
	"github.com/solotubeapp/solo-tube/backend/internal/dict"
	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/segment"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/testutil"
	"github.com/solotubeapp/solo-tube/backend/internal/translate"
)

// Integration tests of the pipeline against Postgres and Redis, with a scripted model
// and a fake YouTube Data API (see internal/testutil).

type rig struct {
	t   *testing.T
	env *testutil.Env
	p   *Pipeline
	llm *testutil.LLM
	yt  *testutil.YouTube
	ins *asynq.Inspector
}

func newRig(t *testing.T) *rig {
	env := testutil.DB(t)
	fake := &testutil.LLM{Handle: testutil.Answer}
	yt := &testutil.YouTube{Channels: map[string]testutil.YTChannel{}, Playlists: map[string][]string{}, Videos: map[string]testutil.YTVideo{}}
	ropt, err := asynq.ParseRedisURI(env.RedisURL)
	testutil.Must(t, err)
	q := asynq.NewClient(ropt)
	t.Cleanup(func() { q.Close() })
	ins := asynq.NewInspector(ropt)
	t.Cleanup(func() { ins.Close() })
	cfg := config.Config{TranslateModel: "fake", ClassifyModel: "fake", EmbedModel: "fake"}
	p := &Pipeline{
		Cfg: cfg, Store: env.Store, LLM: fake, YT: yt.Client(t), Queue: q,
		Translator: translate.New(fake, translate.Options{Model: "fake"}),
		Dict:       &dict.Service{Store: env.Store, LLM: fake, Model: "fake", Redis: env.Redis},
		Log:        slog.New(slog.NewTextHandler(io.Discard, nil)),
	}
	return &rig{t: t, env: env, p: p, llm: fake, yt: yt, ins: ins}
}

func (r *rig) status(id string) (status, reason string) {
	r.t.Helper()
	testutil.Must(r.t, r.env.Pool.QueryRow(context.Background(), `SELECT status, status_reason FROM videos WHERE id = $1`, id).Scan(&status, &reason))
	return status, reason
}

// queued lists the payloads of the pending tasks of a queue with the given type.
func (r *rig) queued(queue, typ string) []string {
	r.t.Helper()
	tasks, err := r.ins.ListPendingTasks(queue)
	if err != nil && !strings.Contains(err.Error(), "not found") {
		r.t.Fatal(err)
	}
	var out []string
	for _, t := range tasks {
		if t.Type == typ {
			out = append(out, string(t.Payload))
		}
	}
	return out
}

func (r *rig) addChannel(id string, crawled bool) {
	r.t.Helper()
	ctx := context.Background()
	h := "@old" + id[2:6]
	topic := int16(2)
	testutil.Must(r.t, r.env.Store.UpsertChannel(ctx, store.Channel{ID: id, Handle: &h, Title: "Old title", DefaultTopicID: &topic}))
	if crawled {
		testutil.Must(r.t, r.env.Store.MarkChannelCrawled(ctx, id))
	}
}

const chA = "UCaaaaaaaaaaaaaaaaaaaaaa"

func TestCrawlChannelFirstCrawl(t *testing.T) {
	r := newRig(t)
	ctx := context.Background()
	r.addChannel(chA, false)
	now := time.Now()
	r.yt.Channels[chA] = testutil.YTChannel{ID: chA, Title: "Fresh title", Uploads: "UUa", Subscribers: 1000, Videos: 4}
	r.yt.Playlists["UUa"] = []string{"good0000001", "short000001", "private0001", "good0000002"}
	r.yt.Videos["good0000001"] = testutil.YTVideo{ID: "good0000001", ChannelID: chA, Title: "Good", PublishedAt: now.Add(-time.Hour), Views: 10}
	r.yt.Videos["good0000002"] = testutil.YTVideo{ID: "good0000002", ChannelID: chA, Title: "Good 2", PublishedAt: now.Add(-48 * time.Hour), Views: 99}
	r.yt.Videos["short000001"] = testutil.YTVideo{ID: "short000001", ChannelID: chA, Title: "Short", PublishedAt: now, Duration: "PT30S"}
	r.yt.Videos["private0001"] = testutil.YTVideo{ID: "private0001", ChannelID: chA, Title: "Private", PublishedAt: now, Privacy: "private"}

	testutil.Must(t, r.p.CrawlChannel(ctx, chA, false))

	ch, err := r.env.Store.GetChannel(ctx, chA)
	testutil.Must(t, err)
	if ch.Title != "Fresh title" || ch.SubscriberCount != 1000 || ch.LastCrawledAt == nil {
		t.Fatalf("channel not refreshed: %+v", ch)
	}
	if ch.Handle == nil || *ch.Handle != "@oldaaaa" {
		t.Fatalf("a channel without a handle on YouTube lost its stored one: %v", ch.Handle)
	}
	for id, want := range map[string]string{"good0000001": "queued_audio", "good0000002": "queued_audio", "short000001": "rejected", "private0001": "rejected"} {
		if got, reason := r.status(id); got != want {
			t.Errorf("%s: status %s (%s), want %s", id, got, reason, want)
		}
	}
	if _, reason := r.status("short000001"); !strings.Contains(reason, "short") {
		t.Errorf("short video reason %q", reason)
	}
}

func TestCrawlChannelNewUploadJumpsQueue(t *testing.T) {
	r := newRig(t)
	ctx := context.Background()
	r.addChannel(chA, true)
	now := time.Now()
	r.yt.Channels[chA] = testutil.YTChannel{ID: chA, Handle: "@fresh", Title: "T", Uploads: "UUa"}
	r.yt.Playlists["UUa"] = []string{"newupload01", "oldupload01"}
	r.yt.Videos["newupload01"] = testutil.YTVideo{ID: "newupload01", ChannelID: chA, PublishedAt: now.Add(-time.Hour)}
	r.yt.Videos["oldupload01"] = testutil.YTVideo{ID: "oldupload01", ChannelID: chA, PublishedAt: now.AddDate(0, -2, 0)}

	testutil.Must(t, r.p.CrawlChannel(ctx, chA, false))
	if s, _ := r.status("newupload01"); s != "queued_audio" {
		t.Fatalf("new upload: %s", s)
	}
	var prio int
	testutil.Must(t, r.env.Pool.QueryRow(ctx, `SELECT priority FROM videos WHERE id = 'newupload01'`).Scan(&prio))
	if prio != 100 {
		t.Fatalf("new upload priority %d, want 100", prio)
	}
	// An old video found on a later crawl is recorded but waits for a backfill.
	if s, _ := r.status("oldupload01"); s != "discovered" {
		t.Fatalf("old upload: %s", s)
	}
	ch, _ := r.env.Store.GetChannel(ctx, chA)
	if *ch.Handle != "@fresh" {
		t.Fatalf("handle not updated: %s", *ch.Handle)
	}
	// With -backfill the old video is queued as well.
	testutil.Must(t, r.p.CrawlChannel(ctx, chA, true))
	if s, _ := r.status("oldupload01"); s != "queued_audio" {
		t.Fatalf("backfill did not queue the old upload: %s", s)
	}
}

func TestCrawlChannelErrors(t *testing.T) {
	r := newRig(t)
	ctx := context.Background()
	if err := r.p.CrawlChannel(ctx, "UCmissing000000000000000", false); !errors.Is(err, store.ErrNotFound) {
		t.Fatalf("unknown channel: %v", err)
	}
	r.addChannel(chA, false)
	r.yt.Channels[chA] = testutil.YTChannel{ID: chA, Title: "T", Uploads: "UUa"}
	r.yt.Playlists["UUa"] = []string{"v0000000001"}
	r.yt.Videos["v0000000001"] = testutil.YTVideo{ID: "v0000000001", ChannelID: chA, PublishedAt: time.Now()}
	for _, ep := range []string{"channels", "playlistItems", "videos"} {
		r.yt.Fail = map[string]int{ep: 500}
		if err := r.p.CrawlChannel(ctx, chA, false); err == nil || !strings.Contains(err.Error(), "HTTP 500") {
			t.Errorf("%s failing: %v", ep, err)
		}
	}
	r.yt.Fail = nil
	ch, _ := r.env.Store.GetChannel(ctx, chA)
	if ch.LastCrawledAt != nil {
		t.Fatal("a failed crawl marked the channel crawled")
	}
	// A database failure while recording videos stops the crawl.
	_, err := r.env.Pool.Exec(ctx, `ALTER TABLE videos RENAME TO videos_gone`)
	testutil.Must(t, err)
	if err := r.p.CrawlChannel(ctx, chA, false); err == nil {
		t.Fatal("crawl with no videos table succeeded")
	}
}

func TestEnqueueAndCrawlAllTasks(t *testing.T) {
	r := newRig(t)
	ctx := context.Background()
	r.addChannel(chA, false)
	r.addChannel("UCbbbbbbbbbbbbbbbbbbbbbb", true)
	testutil.Must(t, r.p.handleCrawlAll(ctx, asynq.NewTask(TaskCrawlAll, nil)))
	got := r.queued(QueueLow, TaskCrawlChannel)
	if len(got) != 2 || !strings.Contains(got[0]+got[1], chA) {
		t.Fatalf("crawl tasks %v", got)
	}
	// A second run while the first tasks are pending is a no-op, not an error.
	testutil.Must(t, r.p.handleCrawlAll(ctx, asynq.NewTask(TaskCrawlAll, nil)))
	if n := len(r.queued(QueueLow, TaskCrawlChannel)); n != 2 {
		t.Fatalf("duplicate crawl tasks: %d", n)
	}
	testutil.Must(t, r.p.EnqueueProcess(ctx, "vid1"))
	testutil.Must(t, r.p.EnqueueProcess(ctx, "vid1"))
	if got := r.queued(QueueDefault, TaskProcessVideo); len(got) != 1 || got[0] != `{"video_id":"vid1"}` {
		t.Fatalf("process tasks %v", got)
	}
	testutil.Must(t, r.p.EnqueueClips(ctx, "vid1"))
	testutil.Must(t, r.p.EnqueueClips(ctx, "vid1"))
	if got := r.queued(QueueLow, TaskClipVideo); len(got) != 1 {
		t.Fatalf("clip tasks %v", got)
	}

	// A closed queue client reports the failure.
	ropt, _ := asynq.ParseRedisURI(r.env.RedisURL)
	closed := asynq.NewClient(ropt)
	closed.Close()
	r.p.Queue = closed
	if err := r.p.EnqueueProcess(ctx, "vid2"); err == nil {
		t.Error("enqueue process on a closed client")
	}
	if err := r.p.EnqueueCrawl(ctx, chA, false); err == nil {
		t.Error("enqueue crawl on a closed client")
	}
	if err := r.p.EnqueueClips(ctx, "vid2"); err == nil {
		t.Error("enqueue clips on a closed client")
	}
	if err := r.p.handleCrawlAll(ctx, nil); err == nil {
		t.Error("crawl all on a closed client")
	}
}

func TestTaskHandlersRejectBadPayloads(t *testing.T) {
	r := newRig(t)
	mux := asynq.NewServeMux()
	r.p.Register(mux)
	r.p.RegisterCatalogUpkeep(mux)
	for _, typ := range []string{TaskCrawlChannel, TaskProcessVideo, TaskClipVideo} {
		err := mux.ProcessTask(context.Background(), asynq.NewTask(typ, []byte("{bad")))
		if !errors.Is(err, asynq.SkipRetry) {
			t.Errorf("%s with a bad payload: %v", typ, err)
		}
	}
	// A crawl task for an unknown channel reaches CrawlChannel.
	err := mux.ProcessTask(context.Background(), asynq.NewTask(TaskCrawlChannel, []byte(`{"channel_id":"UCnope"}`)))
	if !errors.Is(err, store.ErrNotFound) {
		t.Errorf("crawl task: %v", err)
	}
	// A clip task for a video without subtitles is not retried.
	err = mux.ProcessTask(context.Background(), asynq.NewTask(TaskClipVideo, []byte(`{"video_id":"nope"}`)))
	if !errors.Is(err, asynq.SkipRetry) {
		t.Errorf("clip task: %v", err)
	}
}

// ------------------------------------------------------------------ processing

// transcript builds Whisper-style words and segments, one segment per sentence,
// each word 0.4 s long.
func transcript(sentences ...string) ([]segment.Word, []segment.Segment) {
	var words []segment.Word
	var segs []segment.Segment
	at := 0.0
	for _, s := range sentences {
		start := at
		for _, w := range strings.Fields(s) {
			words = append(words, segment.Word{W: strings.Trim(w, ".,?!"), S: at, E: at + 0.35})
			at += 0.4
		}
		segs = append(segs, segment.Segment{Text: s, S: start, E: at, AvgLogprob: -0.1})
		at += 0.3
	}
	return words, segs
}

var speech = []string{
	"Today we are going to talk about how computers learn from data.",
	"It sounds hard, but the main idea is actually quite simple.",
	"You show the machine many examples and it finds the patterns.",
	"Then it uses those patterns to make a guess about new things.",
	"That is the whole trick, and people use it every single day.",
}

func (r *rig) addTranscribed(id string, words []segment.Word, segs []segment.Segment) {
	r.t.Helper()
	ctx := context.Background()
	_, err := r.env.Store.UpsertVideoMeta(ctx, store.VideoMeta{ID: id, ChannelID: chA, Title: "Learning " + id,
		Description: strings.Repeat("d", 700), PublishedAt: time.Now(), DurationSec: 300}, "discovered", "")
	testutil.Must(r.t, err)
	testutil.Must(r.t, r.env.Store.SaveTranscript(ctx, id, "", "stt", "whisper", "en", words, segs))
}

func TestProcessVideoPublishes(t *testing.T) {
	r := newRig(t)
	ctx := context.Background()
	r.addChannel(chA, true)
	w, s := transcript(speech...)
	r.addTranscribed("proc0000001", w, s)
	var readied []string
	r.p.OnReady = func(_ context.Context, id string) { readied = append(readied, id) }

	testutil.Must(t, r.p.ProcessVideo(ctx, "proc0000001"))

	if st, reason := r.status("proc0000001"); st != "ready" {
		t.Fatalf("status %s (%s)", st, reason)
	}
	en, err := r.env.Store.GetTrack(ctx, "proc0000001", "en")
	testutil.Must(t, err)
	if en.Status != "published" || en.CueCount == 0 || en.ModelVersion != "whisper+seg2" {
		t.Fatalf("en track %+v", en)
	}
	vi, err := r.env.Store.GetTrack(ctx, "proc0000001", "vi")
	testutil.Must(t, err)
	if vi.CueCount != en.CueCount || !strings.Contains(string(vi.Cues), "Bản dịch số 1") {
		t.Fatalf("vi track %d cues: %s", vi.CueCount, vi.Cues)
	}
	var level float32
	var cefr string
	testutil.Must(t, r.env.Pool.QueryRow(ctx, `SELECT level, cefr FROM videos WHERE id = 'proc0000001'`).Scan(&level, &cefr))
	if level < 5 || level > 7 || cefr == "" {
		t.Fatalf("analysis level %v %s", level, cefr)
	}
	if len(readied) != 1 || readied[0] != "proc0000001" {
		t.Fatalf("OnReady calls %v", readied)
	}
	if got := r.queued(QueueLow, TaskClipVideo); len(got) != 1 {
		t.Fatalf("clips not enqueued: %v", got)
	}
	// The dictionary prefill asked the model for the video's words.
	if reqs := r.llm.Requests("dictionary"); len(reqs) == 0 && len(r.llm.Requests("")) < 4 {
		t.Fatalf("no prefill request among %d", len(r.llm.Requests("")))
	}

	// Reprocessing a ready video keeps it ready and does not announce it again.
	testutil.Must(t, r.p.ProcessVideo(ctx, "proc0000001"))
	if len(readied) != 1 {
		t.Fatalf("OnReady called on reprocess: %v", readied)
	}
}

func TestProcessVideoRestoresPunctuation(t *testing.T) {
	r := newRig(t)
	ctx := context.Background()
	r.addChannel(chA, true)
	bare := strings.Repeat("we keep talking about the same thing over and over ", 4)
	w, s := transcript(strings.TrimSpace(bare), speech[0], speech[1])
	r.addTranscribed("punct000001", w, s)
	testutil.Must(t, r.p.ProcessVideo(ctx, "punct000001"))
	if len(r.llm.Requests("restore punctuation")) == 0 {
		t.Fatal("bare transcript was not punctuated")
	}
	// A failing punctuation model fails the run (and it is retried).
	r.addTranscribed("punct000002", w, s)
	r.llm.Handle = func(req llm.Request) (llm.Response, error) {
		if strings.Contains(req.System, "restore punctuation") {
			return llm.Response{}, errors.New("model down")
		}
		return testutil.Answer(req)
	}
	if err := r.p.ProcessVideo(ctx, "punct000002"); err == nil || !strings.Contains(err.Error(), "punctuate") {
		t.Fatalf("punctuation failure: %v", err)
	}
}

func TestProcessVideoNeedsReview(t *testing.T) {
	r := newRig(t)
	ctx := context.Background()
	r.addChannel(chA, true)
	w, s := transcript(speech...)
	r.addTranscribed("review00001", w, s)
	// The translation repeats the English: QA holds the video for review.
	r.llm.Handle = func(req llm.Request) (llm.Response, error) {
		resp, err := testutil.Answer(req)
		if strings.Contains(req.Prompt, "cue ids into") {
			var items []map[string]any
			_ = json.Unmarshal([]byte(resp.Text), &items)
			for _, it := range items {
				it["tr"] = it["en"]
			}
			b, _ := json.Marshal(items)
			resp.Text = string(b)
		}
		return resp, err
	}
	var readied int
	r.p.OnReady = func(context.Context, string) { readied++ }
	testutil.Must(t, r.p.ProcessVideo(ctx, "review00001"))
	st, reason := r.status("review00001")
	if st != "needs_review" || !strings.HasPrefix(reason, "QA en=") {
		t.Fatalf("status %s (%s)", st, reason)
	}
	if readied != 0 || len(r.queued(QueueLow, TaskClipVideo)) != 0 {
		t.Fatal("a video held for review was announced or clipped")
	}
	tr, _ := r.env.Store.GetTrack(ctx, "review00001", "vi")
	if tr.Status != "needs_review" {
		t.Fatalf("track status %s", tr.Status)
	}

	// A ready video whose new version fails QA keeps the published one.
	testutil.SeedCatalog(t, r.env.Store)
	testutil.Must(t, r.env.Store.SaveTranscript(ctx, "vid00000001", "", "stt", "whisper", "en", w, s))
	testutil.Must(t, r.env.Store.SetVideoStatus(ctx, "vid00000001", "ready", ""))
	testutil.Must(t, r.p.ProcessVideo(ctx, "vid00000001"))
	if st, _ := r.status("vid00000001"); st != "ready" {
		t.Fatalf("ready video became %s", st)
	}
	old, _ := r.env.Store.GetTrack(ctx, "vid00000001", "vi")
	if !strings.Contains(string(old.Cues), "Chào ngựa vằn.") {
		t.Fatalf("published track replaced: %s", old.Cues)
	}
	// The lease was released: the video can be claimed again.
	if ok, _, _ := r.env.Store.ClaimForProcessing(ctx, "vid00000001", time.Minute); !ok {
		t.Fatal("lease kept after a run that published nothing")
	}
}

func TestProcessVideoNoSpeech(t *testing.T) {
	r := newRig(t)
	ctx := context.Background()
	r.addChannel(chA, true)
	r.addTranscribed("silent00001", []segment.Word{}, []segment.Segment{})
	testutil.Must(t, r.p.ProcessVideo(ctx, "silent00001"))
	if st, reason := r.status("silent00001"); st != "needs_review" || reason != "no speech found" {
		t.Fatalf("status %s (%s)", st, reason)
	}
	// A ready video whose new transcript is empty keeps its subtitles; the run is not retried.
	testutil.SeedCatalog(t, r.env.Store)
	testutil.Must(t, r.env.Store.SaveTranscript(ctx, "vid00000002", "", "stt", "w", "en", []segment.Word{}, []segment.Segment{}))
	testutil.Must(t, r.env.Store.SetVideoStatus(ctx, "vid00000002", "ready", ""))
	if err := r.p.ProcessVideo(ctx, "vid00000002"); !errors.Is(err, asynq.SkipRetry) {
		t.Fatalf("empty reprocess: %v", err)
	}
}

func TestProcessVideoFailures(t *testing.T) {
	r := newRig(t)
	ctx := context.Background()
	r.addChannel(chA, true)
	w, s := transcript(speech...)

	// Not claimable (still discovered): skipped without error.
	_, err := r.env.Store.UpsertVideoMeta(ctx, store.VideoMeta{ID: "disc0000001", ChannelID: chA, Title: "D", PublishedAt: time.Now()}, "discovered", "")
	testutil.Must(t, err)
	testutil.Must(t, r.p.ProcessVideo(ctx, "disc0000001"))

	// Transcribed but the transcript row is gone: not retried.
	r.addTranscribed("notr0000001", w, s)
	_, err = r.env.Pool.Exec(ctx, `DELETE FROM transcripts WHERE video_id = 'notr0000001'`)
	testutil.Must(t, err)
	if err := r.p.ProcessVideo(ctx, "notr0000001"); !errors.Is(err, asynq.SkipRetry) {
		t.Fatalf("missing transcript: %v", err)
	}
	// Malformed words / segments: not retried.
	r.addTranscribed("badw0000001", w, s)
	_, err = r.env.Pool.Exec(ctx, `UPDATE transcripts SET words = '{"x":1}' WHERE video_id = 'badw0000001'`)
	testutil.Must(t, err)
	if err := r.p.ProcessVideo(ctx, "badw0000001"); !errors.Is(err, asynq.SkipRetry) || !strings.Contains(err.Error(), "words") {
		t.Fatalf("bad words: %v", err)
	}
	r.addTranscribed("bads0000001", w, s)
	_, err = r.env.Pool.Exec(ctx, `UPDATE transcripts SET segments = '{"x":1}' WHERE video_id = 'bads0000001'`)
	testutil.Must(t, err)
	if err := r.p.ProcessVideo(ctx, "bads0000001"); !errors.Is(err, asynq.SkipRetry) || !strings.Contains(err.Error(), "segments") {
		t.Fatalf("bad segments: %v", err)
	}

	// Model failures at each step fail the run; the lease is released for the retry.
	for _, c := range []struct {
		id, marker string
		text       string // "" = an error instead of text
		want       string
	}{
		{"failtransl1", "cue ids into", "", "translate"},
		{"failclass01", "You label English videos", "", "classify"},
		{"failclass02", "You label English videos", "not json", "decode classify"},
	} {
		id := c.id
		r.addTranscribed(id, w, s)
		r.llm.Handle = func(req llm.Request) (llm.Response, error) {
			if strings.Contains(req.System, c.marker) || strings.Contains(req.Prompt, c.marker) {
				if c.text == "" {
					return llm.Response{}, errors.New("model down")
				}
				return llm.Response{Text: c.text, Model: "fake"}, nil
			}
			return testutil.Answer(req)
		}
		if err := r.p.ProcessVideo(ctx, id); err == nil || !strings.Contains(err.Error(), c.want) {
			t.Errorf("%s: %v", c.id, err)
		}
		if ok, _, _ := r.env.Store.ClaimForProcessing(ctx, id, time.Minute); !ok {
			t.Errorf("%s: lease not released", c.id)
		}
	}
	r.llm.Handle = testutil.Answer
	r.llm.EmbedErr = errors.New("embed down")
	r.addTranscribed("failembed01", w, s)
	if err := r.p.ProcessVideo(ctx, "failembed01"); err == nil || !strings.Contains(err.Error(), "embed") {
		t.Errorf("embed: %v", err)
	}
	r.llm.EmbedErr = nil

	// A dictionary prefill failure only logs: the video is still published.
	r.addTranscribed("dictfail001", w, s)
	r.llm.Handle = func(req llm.Request) (llm.Response, error) {
		if strings.HasPrefix(req.Prompt, "Words:") {
			return llm.Response{}, errors.New("dict down")
		}
		return testutil.Answer(req)
	}
	testutil.Must(t, r.p.ProcessVideo(ctx, "dictfail001"))
	if st, _ := r.status("dictfail001"); st != "ready" {
		t.Fatalf("dictionary failure blocked publishing: %s", st)
	}
}

func TestHandleProcessMarksFailedWhenNotRetried(t *testing.T) {
	r := newRig(t)
	ctx := context.Background()
	r.addChannel(chA, true)
	w, s := transcript(speech...)
	r.addTranscribed("handle00001", w, s)
	_, err := r.env.Pool.Exec(ctx, `UPDATE transcripts SET words = '"x"' WHERE video_id = 'handle00001'`)
	testutil.Must(t, err)
	b, _ := json.Marshal(VideoPayload{VideoID: "handle00001"})
	if err := r.p.handleProcess(ctx, asynq.NewTask(TaskProcessVideo, b)); !errors.Is(err, asynq.SkipRetry) {
		t.Fatalf("handleProcess: %v", err)
	}
	if st, reason := r.status("handle00001"); st != "failed" || !strings.Contains(reason, "words") {
		t.Fatalf("status %s (%s)", st, reason)
	}
	// A retryable error (model down) leaves the status for the next attempt.
	r.addTranscribed("handle00002", w, s)
	r.llm.Handle = func(llm.Request) (llm.Response, error) { return llm.Response{}, errors.New("down") }
	b, _ = json.Marshal(VideoPayload{VideoID: "handle00002"})
	if err := r.p.handleProcess(ctx, asynq.NewTask(TaskProcessVideo, b)); err == nil {
		t.Fatal("handleProcess succeeded with the model down")
	}
	// Outside a worker the retry count is unknown (0 of 0), so the run counts as the last.
	if st, _ := r.status("handle00002"); st != "failed" {
		t.Fatalf("status %s", st)
	}
}

func TestProcessClipsTask(t *testing.T) {
	r := newRig(t)
	ctx := context.Background()
	testutil.SeedCatalog(t, r.env.Store)
	// Seeded tracks are 4 s long: too short for a clip, no model call.
	testutil.Must(t, r.p.ProcessClips(ctx, "vid00000001"))
	if len(r.llm.Requests("You pick short clips")) != 0 {
		t.Fatal("model asked for clips of a 4 s video")
	}
	// A track held for review gives no clips.
	_, err := r.env.Pool.Exec(ctx, `UPDATE subtitle_tracks SET status = 'needs_review' WHERE video_id = 'vid00000002'`)
	testutil.Must(t, err)
	testutil.Must(t, r.p.ProcessClips(ctx, "vid00000002"))

	// A long track: the model's picks are validated and stored.
	cues := clipCues()
	b, _ := json.Marshal(cues)
	score := float32(1)
	testutil.Must(t, r.env.Store.SaveTrack(ctx, store.Track{VideoID: "vid00000003", Lang: "en", Kind: "original", Source: "stt",
		ModelVersion: "t", Cues: b, CueCount: len(cues), QAScore: &score, QAIssues: json.RawMessage(`[]`), Status: "published"}))
	r.llm.Handle = func(req llm.Request) (llm.Response, error) {
		return llm.Response{Text: `{"clips":[{"first":1,"last":6,"title":"First","score":0.9},{"first":2,"last":3,"title":"bad","score":1}]}`, Model: "fake"}, nil
	}
	testutil.Must(t, r.p.ProcessClips(ctx, "vid00000003"))
	var n int
	testutil.Must(t, r.env.Pool.QueryRow(ctx, `SELECT count(*) FROM clips WHERE video_id = 'vid00000003'`).Scan(&n))
	if n != 1 {
		t.Fatalf("clips stored: %d", n)
	}
	// Model and JSON failures surface; malformed cues are not retried.
	r.llm.Handle = func(llm.Request) (llm.Response, error) { return llm.Response{}, errors.New("down") }
	if err := r.p.ProcessClips(ctx, "vid00000003"); err == nil {
		t.Error("model failure ignored")
	}
	r.llm.Handle = func(llm.Request) (llm.Response, error) { return llm.Response{Text: "nope"}, nil }
	if err := r.p.ProcessClips(ctx, "vid00000003"); err == nil {
		t.Error("bad JSON ignored")
	}
	_, err = r.env.Pool.Exec(ctx, `UPDATE subtitle_tracks SET cues = '[{"i":"x"}]' WHERE video_id = 'vid00000003' AND lang = 'en'`)
	testutil.Must(t, err)
	if err := r.p.ProcessClips(ctx, "vid00000003"); !errors.Is(err, asynq.SkipRetry) {
		t.Errorf("bad cues: %v", err)
	}
}

// ------------------------------------------------------------------ periodic jobs

func TestSweepTrendingNightly(t *testing.T) {
	r := newRig(t)
	ctx := context.Background()
	testutil.SeedCatalog(t, r.env.Store)
	r.addChannel(chA, true)
	w, s := transcript(speech...)
	r.addTranscribed("stuck000001", w, s)
	_, err := r.env.Pool.Exec(ctx, `UPDATE videos SET updated_at = now() - interval '2 hours' WHERE id = 'stuck000001'`)
	testutil.Must(t, err)
	// A queued video whose audio attempts are used up fails.
	_, err = r.env.Store.UpsertVideoMeta(ctx, store.VideoMeta{ID: "exhaust0001", ChannelID: chA, Title: "E", PublishedAt: time.Now()}, "queued_audio", "")
	testutil.Must(t, err)
	_, err = r.env.Pool.Exec(ctx, `UPDATE videos SET attempts = $1 WHERE id = 'exhaust0001'`, MaxAudioAttempts)
	testutil.Must(t, err)

	mux := asynq.NewServeMux()
	r.p.Register(mux)
	for _, typ := range []string{TaskSweep, TaskTrending, TaskNightly} {
		if err := mux.ProcessTask(ctx, asynq.NewTask(typ, nil)); err != nil {
			t.Fatalf("%s: %v", typ, err)
		}
	}
	if got := r.queued(QueueDefault, TaskProcessVideo); len(got) != 1 || !strings.Contains(got[0], "stuck000001") {
		t.Fatalf("stuck video not re-enqueued: %v", got)
	}
	if st, reason := r.status("exhaust0001"); st != "failed" || !strings.Contains(reason, "4 times") {
		t.Fatalf("exhausted job: %s (%s)", st, reason)
	}

	// Database failures surface from each job.
	_, err = r.env.Pool.Exec(ctx, `DROP TABLE videos CASCADE`)
	testutil.Must(t, err)
	for _, typ := range []string{TaskSweep, TaskTrending, TaskNightly} {
		if err := mux.ProcessTask(ctx, asynq.NewTask(typ, nil)); err == nil {
			t.Errorf("%s succeeded without a videos table", typ)
		}
	}
}

func TestSweepStepFailures(t *testing.T) {
	r := newRig(t)
	ctx := context.Background()
	r.addChannel(chA, true)
	w, s := transcript(speech...)
	r.addTranscribed("stuck000001", w, s)
	_, err := r.env.Pool.Exec(ctx, `UPDATE videos SET updated_at = now() - interval '2 hours' WHERE id = 'stuck000001'`)
	testutil.Must(t, err)
	ropt, _ := asynq.ParseRedisURI(r.env.RedisURL)
	closed := asynq.NewClient(ropt)
	closed.Close()
	r.p.Queue = closed
	if err := r.p.handleSweep(ctx, nil); err == nil {
		t.Error("sweep ignored an enqueue failure")
	}
	r.p.Queue = asynq.NewClient(ropt)
	defer r.p.Queue.Close()
	// The partition step fails when the parent table is missing.
	_, err = r.env.Pool.Exec(ctx, `DROP TABLE events CASCADE`)
	testutil.Must(t, err)
	if err := r.p.handleSweep(ctx, nil); err == nil {
		t.Error("sweep ignored a partition failure")
	}
	// Trending works but clip popularity fails; lemma counts fail after popularity.
	_, err = r.env.Pool.Exec(ctx, `DROP TABLE clips CASCADE`)
	testutil.Must(t, err)
	if err := r.p.handleTrending(ctx, nil); err == nil {
		t.Error("trending ignored a clip popularity failure")
	}
	_, err = r.env.Pool.Exec(ctx, `DROP TABLE video_lemmas CASCADE`)
	testutil.Must(t, err)
	if err := r.p.handleNightly(ctx, nil); err == nil {
		t.Error("nightly ignored a lemma count failure")
	}
}

func TestRefreshStaleMetadata(t *testing.T) {
	r := newRig(t)
	ctx := context.Background()
	r.addChannel(chA, true)
	now := time.Now()
	for _, id := range []string{"keep0000001", "priv0000001", "block000001", "gone0000001", "fresh000001"} {
		_, err := r.env.Store.UpsertVideoMeta(ctx, store.VideoMeta{ID: id, ChannelID: chA, Title: "old " + id, PublishedAt: now.AddDate(0, -3, 0)}, "ready", "")
		testutil.Must(t, err)
	}
	_, err := r.env.Pool.Exec(ctx, `UPDATE videos SET metadata_refreshed_at = now() - interval '40 days' WHERE id <> 'fresh000001'`)
	testutil.Must(t, err)
	r.yt.Videos["keep0000001"] = testutil.YTVideo{ID: "keep0000001", ChannelID: chA, Title: "new title", PublishedAt: now, Views: 5}
	r.yt.Videos["priv0000001"] = testutil.YTVideo{ID: "priv0000001", ChannelID: chA, Title: "p", PublishedAt: now, Privacy: "private"}
	r.yt.Videos["block000001"] = testutil.YTVideo{ID: "block000001", ChannelID: chA, Title: "b", PublishedAt: now, Blocked: []string{"VN"}}

	testutil.Must(t, r.p.RefreshStaleMetadata(ctx))

	var title string
	testutil.Must(t, r.env.Pool.QueryRow(ctx, `SELECT title FROM videos WHERE id = 'keep0000001'`).Scan(&title))
	if title != "new title" {
		t.Fatalf("title not refreshed: %s", title)
	}
	for id, want := range map[string]string{
		"keep0000001": "ready", "priv0000001": "hidden", "block000001": "hidden", "gone0000001": "hidden", "fresh000001": "ready",
	} {
		if st, reason := r.status(id); st != want {
			t.Errorf("%s: %s (%s), want %s", id, st, reason, want)
		}
	}
	if _, reason := r.status("gone0000001"); reason != "removed from YouTube" {
		t.Errorf("gone reason %q", reason)
	}
	if _, reason := r.status("block000001"); reason != "blocked in Vietnam" {
		t.Errorf("blocked reason %q", reason)
	}
	// Nothing stale left: a second run makes no API call.
	hits := r.yt.Hits("videos")
	testutil.Must(t, r.p.RefreshStaleMetadata(ctx))
	if r.yt.Hits("videos") != hits {
		t.Fatal("second run called the API")
	}

	// API and database failures surface (and through the task handler).
	_, err = r.env.Pool.Exec(ctx, `UPDATE videos SET metadata_refreshed_at = now() - interval '40 days', status = 'ready'`)
	testutil.Must(t, err)
	r.yt.Fail = map[string]int{"videos": 403}
	mux := asynq.NewServeMux()
	r.p.RegisterCatalogUpkeep(mux)
	if err := mux.ProcessTask(ctx, asynq.NewTask(TaskRefreshMetadata, nil)); err == nil || !strings.Contains(err.Error(), "refresh metadata") {
		t.Fatalf("API failure: %v", err)
	}
	r.yt.Fail = nil
	_, err = r.env.Pool.Exec(ctx, `ALTER TABLE videos ADD CONSTRAINT no_titles CHECK (title = '')  NOT VALID`)
	testutil.Must(t, err)
	if err := r.p.RefreshStaleMetadata(ctx); err == nil {
		t.Fatal("upsert failure ignored")
	}
	_, err = r.env.Pool.Exec(ctx, `DROP TABLE videos CASCADE`)
	testutil.Must(t, err)
	if err := r.p.RefreshStaleMetadata(ctx); err == nil {
		t.Fatal("missing table ignored")
	}
}

func TestRefreshMetadataStatusFailures(t *testing.T) {
	r := newRig(t)
	ctx := context.Background()
	r.addChannel(chA, true)
	now := time.Now()
	r.yt.Videos["priv0000001"] = testutil.YTVideo{ID: "priv0000001", ChannelID: chA, Title: "p", PublishedAt: now, Privacy: "private"}
	r.yt.Videos["block000001"] = testutil.YTVideo{ID: "block000001", ChannelID: chA, Title: "b", PublishedAt: now, Blocked: []string{"VN"}}
	for _, id := range []string{"priv0000001", "block000001", "gone0000001"} {
		_, err := r.env.Store.UpsertVideoMeta(ctx, store.VideoMeta{ID: id, ChannelID: chA, Title: "t", PublishedAt: now}, "ready", "")
		testutil.Must(t, err)
	}
	// Status changes fail while metadata upserts still work.
	_, err := r.env.Pool.Exec(ctx, `ALTER TABLE videos ADD CONSTRAINT no_hidden CHECK (status <> 'hidden') NOT VALID`)
	testutil.Must(t, err)
	for _, id := range []string{"priv0000001", "block000001", "gone0000001"} {
		if _, err := r.p.refreshMetadata(ctx, []string{id}); err == nil {
			t.Errorf("%s: hiding failure ignored", id)
		}
	}
}

func TestMaintenanceBudgetsAndFailures(t *testing.T) {
	r := newRig(t)
	ctx := context.Background()
	testutil.SeedCatalog(t, r.env.Store)
	r.p.Cfg.EventsRetentionDays, r.p.Cfg.RecRequestsRetentionDays = 30, 0
	testutil.Must(t, r.p.RunMaintenance(ctx, 0))
	// A cancelled context stops the run.
	cctx, cancel := context.WithCancel(ctx)
	cancel()
	if err := r.p.RunMaintenance(cctx, time.Hour); err == nil {
		t.Fatal("cancelled maintenance succeeded")
	}
	mux := asynq.NewServeMux()
	r.p.RegisterCatalogUpkeep(mux)
	testutil.Must(t, mux.ProcessTask(ctx, asynq.NewTask(TaskDBMaintenance, nil)))

	// Each step's database failure stops the run.
	for _, table := range []string{"user_devices", "referral_redemptions", "events"} {
		_, err := r.env.Pool.Exec(ctx, `ALTER TABLE `+table+` RENAME TO `+table+`_gone`)
		testutil.Must(t, err)
		if err := r.p.RunMaintenance(ctx, 0); err == nil {
			t.Errorf("maintenance without %s succeeded", table)
		}
		if err := mux.ProcessTask(ctx, asynq.NewTask(TaskDBMaintenance, nil)); err == nil || !strings.Contains(err.Error(), "db maintenance") {
			t.Errorf("task without %s: %v", table, err)
		}
		_, err = r.env.Pool.Exec(ctx, `ALTER TABLE `+table+`_gone RENAME TO `+table)
		testutil.Must(t, err)
	}
}
