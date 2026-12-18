package batch

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"math"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/config"
	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/pipeline"
	"github.com/solotubeapp/solo-tube/backend/internal/segment"
	"github.com/solotubeapp/solo-tube/backend/internal/stt"
	"github.com/solotubeapp/solo-tube/backend/internal/translate"
	"github.com/solotubeapp/solo-tube/backend/internal/youtube"
)

// ---------- clock ----------

type clock struct {
	mu sync.Mutex
	t  time.Time
}

func (c *clock) Now() time.Time { c.mu.Lock(); defer c.mu.Unlock(); return c.t }
func (c *clock) Sleep(ctx context.Context, d time.Duration) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	c.mu.Lock()
	c.t = c.t.Add(d)
	c.mu.Unlock()
	return nil
}

// ---------- buckets ----------

func TestBucket(t *testing.T) {
	t0 := time.Date(2026, 12, 18, 0, 0, 0, 0, time.UTC)
	b := NewBucket(1800, time.Hour, t0)
	b.Take(t0, 1500)
	if got := b.Now(t0); got != 300 {
		t.Fatalf("level %v", got)
	}
	// 0.5 s of audio comes back per second.
	if w := b.Wait(t0, 600); w != 600*time.Second {
		t.Fatalf("wait %v", w)
	}
	if got := b.Now(t0.Add(2 * time.Hour)); got != 1800 {
		t.Fatalf("not capped: %v", got)
	}
	if w := b.Wait(t0, 1801); w != time.Duration(math.MaxInt64) {
		t.Fatalf("over cap should never fit: %v", w)
	}
	b.Set(t0, 5000)
	if b.Level != 1800 {
		t.Fatalf("set above cap: %v", b.Level)
	}
}

// ---------- chunk planning ----------

func TestPlanChunksCutsInSilences(t *testing.T) {
	sil := []Silence{{100, 101}, {590, 592}, {640, 641}, {1195, 1196.5}, {1300, 1301}}
	spans := PlanChunks(1500, sil, 600, 690)
	want := []Span{{0, 591}, {591, 1195.75}, {1195.75, 1500}}
	if len(spans) != len(want) {
		t.Fatalf("spans %v", spans)
	}
	for i := range want {
		if math.Abs(spans[i].Start-want[i].Start) > 1e-9 || math.Abs(spans[i].End-want[i].End) > 1e-9 {
			t.Fatalf("span %d = %v, want %v", i, spans[i], want[i])
		}
	}
}

func TestPlanChunksNoSilenceAndShort(t *testing.T) {
	if s := PlanChunks(650, nil, 600, 690); len(s) != 1 || s[0] != (Span{0, 650}) {
		t.Fatalf("short audio should be one chunk: %v", s)
	}
	s := PlanChunks(1400, nil, 600, 690)
	if len(s) != 3 || s[0].End != 600 || s[1].End != 1200 || s[2].End != 1400 {
		t.Fatalf("hard cuts: %v", s)
	}
	for _, sp := range PlanChunks(2400, []Silence{{10, 11}}, 600, 690) {
		if sp.Len() > 690 {
			t.Fatalf("chunk too long: %v", sp)
		}
	}
}

func TestParseProbe(t *testing.T) {
	out := `Input #0, ogg, from 'audio.ogg':
  Duration: 00:10:21.43, start: 0.000000, bitrate: 33 kb/s
[silencedetect @ 0x1] silence_start: 12.5
[silencedetect @ 0x1] silence_end: 13.25 | silence_duration: 0.75
[silencedetect @ 0x1] silence_start: -0.01
[silencedetect @ 0x1] silence_end: 0.4 | silence_duration: 0.41
size=N/A time=00:10:21.43 bitrate=N/A speed= 600x`
	d, sil, err := parseProbe(out)
	if err != nil || math.Abs(d-621.43) > 1e-6 || len(sil) != 2 || sil[0] != (Silence{12.5, 13.25}) || sil[1].Start != 0 {
		t.Fatalf("d=%v sil=%v err=%v", d, sil, err)
	}
	if _, _, err := parseProbe("garbage"); err == nil {
		t.Fatal("want error without duration")
	}
}

// ---------- selection ----------

type fakeYT struct{ videos map[string][]youtube.Video }

func (f fakeYT) ResolveChannel(_ context.Context, id string) (youtube.Channel, error) {
	if id == "UCbroken0000000000000000" {
		return youtube.Channel{}, errors.New("boom")
	}
	return youtube.Channel{ID: id, Title: "T-" + id, UploadsPlaylist: "UU" + id}, nil
}
func (f fakeYT) UploadIDs(_ context.Context, pl string, max int) ([]string, error) {
	var ids []string
	for _, v := range f.videos[strings.TrimPrefix(pl, "UU")] {
		ids = append(ids, v.ID)
	}
	return ids, nil
}
func (f fakeYT) Videos(_ context.Context, ids []string) ([]youtube.Video, error) {
	var out []youtube.Video
	for _, vs := range f.videos {
		for _, v := range vs {
			for _, id := range ids {
				if v.ID == id {
					out = append(out, v)
				}
			}
		}
	}
	return out, nil
}

func vid(id, ch string, views int64, dur time.Duration) youtube.Video {
	return youtube.Video{ID: id, ChannelID: ch, Title: id, Duration: dur, Views: views, Embeddable: true, PrivacyStatus: "public"}
}

func TestSelectRotatesTopicsAndFilters(t *testing.T) {
	csv := "topic,rank,channel,handle,channel_id\n" +
		"Business & Startup,1,B1,@b1,UCb1\n" +
		"Business & Startup,2,B2,@b2,UCb2\n" +
		"Tech & AI,1,T1,@t1,UCt1\n" +
		"Tech & AI,3,T3,@t3,UCt3\n" + // over -top 2
		"Travel,1,Broken,@x,UCbroken0000000000000000\n"
	rows, err := ReadChannels(strings.NewReader(csv), 2)
	if err != nil || len(rows) != 4 {
		t.Fatalf("rows %v err %v", rows, err)
	}
	yt := fakeYT{videos: map[string][]youtube.Video{
		"UCb1": {vid("b1a", "UCb1", 10, 5*time.Minute), vid("b1b", "UCb1", 99, 8*time.Minute),
			vid("b1long", "UCb1", 1000, 50*time.Minute), vid("b1short", "UCb1", 1000, 50*time.Second)},
		"UCb2": {vid("b2a", "UCb2", 5, 3*time.Minute)},
		"UCt1": {vid("t1a", "UCt1", 7, 12*time.Minute), vid("t1b", "UCt1", 3, 12*time.Minute), vid("t1c", "UCt1", 1, 12*time.Minute)},
	}}
	q, errs := Select(context.Background(), yt, rows, SelectOptions{PerChannel: 2, Window: 200, MaxDuration: 40 * time.Minute})
	if len(errs) != 1 {
		t.Fatalf("want the broken channel reported, got %v", errs)
	}
	var got []string
	for _, it := range q.Items {
		got = append(got, it.ID)
	}
	// Round 1: best of B1, best of T1, best of B2; round 2: B1's 2nd, T1's 2nd.
	want := "b1b,t1a,b2a,b1a,t1b"
	if strings.Join(got, ",") != want {
		t.Fatalf("order %v, want %v", got, want)
	}
	if q.Items[0].TopicID != 1 || q.Items[1].TopicID != 2 || q.Items[0].VideoRank != 1 {
		t.Fatalf("labels: %+v", q.Items[:2])
	}
}

// ---------- gemini gate ----------

type countRT struct {
	mu    sync.Mutex
	n     int
	reply func(n int) (int, string)
}

func (c *countRT) RoundTrip(r *http.Request) (*http.Response, error) {
	c.mu.Lock()
	c.n++
	n := c.n
	c.mu.Unlock()
	code, body := 200, `{}`
	if c.reply != nil {
		code, body = c.reply(n)
	}
	return &http.Response{StatusCode: code, Body: io.NopCloser(strings.NewReader(body)), Header: http.Header{}, Request: r}, nil
}

func newTestStore(t *testing.T, now time.Time) (*Store, Paths) {
	t.Helper()
	p := Paths{Root: t.TempDir()}
	st, err := OpenStore(p, DefaultLimits, now)
	if err != nil {
		t.Fatal(err)
	}
	return st, p
}

func TestGeminiGatePacesCapsAndDetectsDailyQuota(t *testing.T) {
	clk := &clock{t: time.Date(2026, 12, 18, 12, 0, 0, 0, time.UTC)}
	st, _ := newTestStore(t, clk.Now())
	rt := &countRT{}
	g := &GeminiGate{Store: st, PerDay: 3, MinInterval: 5 * time.Second, Base: rt, Now: clk.Now, Sleep: clk.Sleep}
	c := &http.Client{Transport: g}
	gen := "https://x/v1beta/models/m:generateContent"
	start := clk.Now()
	for i := 0; i < 3; i++ {
		resp, err := c.Post(gen, "application/json", strings.NewReader("{}"))
		if err != nil || resp.StatusCode != 200 {
			t.Fatalf("call %d: %v %v", i, resp, err)
		}
	}
	if el := clk.Now().Sub(start); el != 10*time.Second {
		t.Fatalf("pacing: 3 calls took %v, want 10s", el)
	}
	// Cap reached: answered locally, nothing sent.
	resp, _ := c.Post(gen, "application/json", strings.NewReader("{}"))
	body, _ := io.ReadAll(resp.Body)
	if resp.StatusCode != 429 || !strings.Contains(string(body), "PerDay") || rt.n != 3 {
		t.Fatalf("cap: status %d body %s sent %d", resp.StatusCode, body, rt.n)
	}
	if g.Remaining() != 0 {
		t.Fatal("remaining should be 0")
	}
	// Embeddings are not counted.
	if _, err := c.Post("https://x/v1beta/models/e:batchEmbedContents", "application/json", strings.NewReader("{}")); err != nil || rt.n != 4 {
		t.Fatalf("embed passthrough: %v %d", err, rt.n)
	}
	// Next Pacific day: fresh budget. Google's own daily 429 marks the day exhausted.
	clk.Sleep(context.Background(), 24*time.Hour)
	rt.reply = func(int) (int, string) {
		return 429, `{"error":{"details":[{"violations":[{"quotaId":"GenerateRequestsPerDayPerProjectPerModel-FreeTier"}]}]}}`
	}
	if g.Remaining() != 3 {
		t.Fatalf("new day remaining %d", g.Remaining())
	}
	resp, _ = c.Post(gen, "application/json", strings.NewReader("{}"))
	if resp.StatusCode != 429 || g.Remaining() != 0 {
		t.Fatalf("daily 429 not detected: %d %d", resp.StatusCode, g.Remaining())
	}
	// And the llm client turns that into ErrQuotaExhausted without retrying.
	gem := llm.NewGemini("k")
	gem.HTTP.Transport = g
	_, err := gem.Generate(context.Background(), llm.Request{Model: "m", Prompt: "hi"})
	if !errors.Is(err, llm.ErrQuotaExhausted) {
		t.Fatalf("want ErrQuotaExhausted, got %v", err)
	}
}

// ---------- full run with fakes ----------

// fakeMedia writes placeholder files and reports a fixed duration with a silence every 60 s.
type fakeMedia struct {
	offline bool
	dur     map[string]float64
	short   map[string]bool
	fail    map[string]error
	tmpDir  []string
}

func (m *fakeMedia) IsShort(_ context.Context, id string) (bool, error) {
	if m.offline {
		return false, errors.New("dial tcp: no route to host")
	}
	return m.short[id], nil
}
func (m *fakeMedia) Fetch(_ context.Context, id, dir string) (string, error) {
	if err := m.fail[id]; err != nil {
		return "", err
	}
	m.tmpDir = append(m.tmpDir, dir)
	p := filepath.Join(dir, "src.webm")
	return p, os.WriteFile(p, []byte("audio:"+id), 0o644)
}
func (m *fakeMedia) Encode(_ context.Context, src, dst string) error {
	b, _ := os.ReadFile(src)
	return os.WriteFile(dst, b, 0o644)
}
func (m *fakeMedia) Probe(_ context.Context, path string) (float64, []Silence, error) {
	b, _ := os.ReadFile(path)
	id := strings.TrimPrefix(string(b), "audio:")
	d := m.dur[id]
	var sil []Silence
	for s := 59.0; s < d; s += 60 {
		sil = append(sil, Silence{s, s + 0.5})
	}
	return d, sil, nil
}
func (m *fakeMedia) Cut(_ context.Context, src, dst string, start, dur float64) error {
	b, _ := os.ReadFile(src)
	return os.WriteFile(dst, []byte(fmt.Sprintf("%s|%.3f|%.3f", b, start, dur)), 0o644)
}

// fakeGroq models Groq's buckets: 1800 audio s per hour (0.5/s back), 100 requests/day.
type fakeGroq struct {
	bare     bool // return text without punctuation (Whisper does this on fast speech)
	clk      *clock
	media    *fakeMedia
	hour     Bucket
	req      Bucket
	day      Bucket
	calls    int
	audio    float64
	failNext int
}

func (g *fakeGroq) Transcribe(_ context.Context, path, _ string) (stt.Transcript, stt.Limits, error) {
	b, _ := os.ReadFile(path)
	parts := strings.Split(string(b), "|")
	id := strings.TrimPrefix(parts[0], "audio:")
	secs := g.media.dur[id]
	if len(parts) == 3 {
		secs, _ = strconv.ParseFloat(parts[2], 64)
	}
	now := g.clk.Now()
	need := math.Max(10, math.Ceil(secs))
	lim := func() stt.Limits {
		return stt.Limits{LimitRequests: 100, RemainingRequests: int(g.req.Now(now)), LimitAudio: 1800,
			RemainingAudio: int(g.hour.Now(now)), ResetRequests: -1, ResetAudio: -1}
	}
	if g.failNext > 0 {
		g.failNext--
		return stt.Transcript{}, lim(), errors.New("connection reset")
	}
	if g.hour.Now(now) < need {
		return stt.Transcript{}, lim(), &stt.RateLimitError{RetryAfter: g.hour.Wait(now, need),
			Message: "Rate limit reached on seconds of audio per hour (ASH): Limit 1800"}
	}
	if g.day.Now(now) < need {
		return stt.Transcript{}, lim(), &stt.RateLimitError{RetryAfter: g.day.Wait(now, need),
			Message: "Rate limit reached on seconds of audio per day (ASD): Limit 7200"}
	}
	if g.req.Now(now) < 1 {
		return stt.Transcript{}, lim(), &stt.RateLimitError{RetryAfter: time.Hour, Message: "requests per day (RPD)"}
	}
	g.hour.Take(now, need)
	g.day.Take(now, need)
	g.req.Take(now, 1)
	g.calls++
	g.audio += secs
	// One sentence every 4 s.
	var tr stt.Transcript
	tr.Model, tr.Language, tr.Duration = stt.Model, "en", secs
	for s := 0.0; s+3 < secs; s += 4 {
		last := "today."
		if g.bare {
			last = "today"
		}
		words := []string{"We", "tested", "part", strconv.Itoa(int(s)), last}
		var text []string
		for i, w := range words {
			ws := s + float64(i)*0.5
			tr.Words = append(tr.Words, segment.Word{W: w, S: ws, E: ws + 0.4})
			text = append(text, w)
		}
		tr.Segments = append(tr.Segments, segment.Segment{Text: strings.Join(text, " "), S: s, E: s + 2.4, AvgLogprob: -0.1})
	}
	return tr, lim(), nil
}

var (
	reRange = regexp.MustCompile(`cue ids into \w+: (\d+) to (\d+)`)
	reLine  = regexp.MustCompile(`(?m)^(\d+) \| [\d.]+ \| (.*)$`)
)

// fakeGeminiServer answers translate, review, classify and embed calls.
func fakeGeminiServer(t *testing.T, dailyLimit *int) *httptest.Server {
	var mu sync.Mutex
	count := 0
	return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			Contents []struct {
				Parts []struct{ Text string } `json:"parts"`
			} `json:"contents"`
			SystemInstruction *struct {
				Parts []struct{ Text string } `json:"parts"`
			} `json:"systemInstruction"`
		}
		_ = json.NewDecoder(r.Body).Decode(&req)
		if strings.Contains(r.URL.Path, "batchEmbedContents") {
			v := make([]float32, 768)
			v[0] = 1
			_ = json.NewEncoder(w).Encode(map[string]any{"embeddings": []any{map[string]any{"values": v}}})
			return
		}
		mu.Lock()
		count++
		n := count
		mu.Unlock()
		if dailyLimit != nil && n > *dailyLimit {
			w.WriteHeader(429)
			io.WriteString(w, `{"error":{"code":429,"details":[{"violations":[{"quotaId":"GenerateRequestsPerDayPerProjectPerModel-FreeTier"}]}]}}`)
			return
		}
		sys, prompt := "", req.Contents[0].Parts[0].Text
		if req.SystemInstruction != nil {
			sys = req.SystemInstruction.Parts[0].Text
		}
		var text string
		switch {
		case strings.Contains(sys, "label English videos"):
			text = `{"topics":[{"slug":"tech","weight":1}],"tags":[{"slug":"ai","weight":0.8}],"level":6,"why":"test"}`
		case strings.Contains(sys, "senior editor"):
			text = `[]`
		case strings.Contains(sys, "restore punctuation"):
			// Add a full stop every 6 words.
			ws := strings.Fields(prompt)
			for i := range ws {
				if i%6 == 5 {
					ws[i] += "."
				}
			}
			text = strings.Join(ws, " ")
		default:
			m := reRange.FindStringSubmatch(prompt)
			if m == nil {
				t.Errorf("unexpected prompt: %.200s", prompt)
				w.WriteHeader(400)
				return
			}
			lo, _ := strconv.Atoi(m[1])
			hi, _ := strconv.Atoi(m[2])
			en := map[int]string{}
			for _, l := range reLine.FindAllStringSubmatch(prompt, -1) {
				id, _ := strconv.Atoi(l[1])
				en[id] = l[2]
			}
			var items []map[string]any
			for id := lo; id <= hi; id++ {
				items = append(items, map[string]any{"id": id, "en": en[id], "tr": "Chúng tôi đã thử phần này hôm nay."})
			}
			b, _ := json.Marshal(items)
			text = string(b)
		}
		_ = json.NewEncoder(w).Encode(map[string]any{
			"candidates":    []any{map[string]any{"content": map[string]any{"parts": []any{map[string]any{"text": text}}}, "finishReason": "STOP"}},
			"usageMetadata": map[string]any{"promptTokenCount": 100, "candidatesTokenCount": 50},
			"modelVersion":  "gemini-3.1-flash-lite",
		})
	}))
}

type harness struct {
	r     *Runner
	clk   *clock
	media *fakeMedia
	groq  *fakeGroq
	st    *Store
	p     Paths
}

func newHarness(t *testing.T, items []Item, gemLimit *int) *harness {
	t.Helper()
	clk := &clock{t: time.Date(2026, 12, 18, 15, 0, 0, 0, time.UTC)}
	st, p := newTestStore(t, clk.Now())
	media := &fakeMedia{dur: map[string]float64{}, short: map[string]bool{}, fail: map[string]error{}}
	for _, it := range items {
		media.dur[it.ID] = float64(it.DurationSec)
	}
	groq := &fakeGroq{clk: clk, media: media, hour: NewBucket(1800, time.Hour, clk.Now()),
		req: NewBucket(100, 24*time.Hour, clk.Now()), day: NewBucket(7200, 24*time.Hour, clk.Now())}
	srv := fakeGeminiServer(t, gemLimit)
	t.Cleanup(srv.Close)
	gate := &GeminiGate{Store: st, PerDay: DefaultLimits.GeminiPerDay, MinInterval: 5 * time.Second,
		Base: http.DefaultTransport, Now: clk.Now, Sleep: func(context.Context, time.Duration) error { return nil }}
	gem := llm.NewGemini("k")
	gem.BaseURL = srv.URL + "/v1beta"
	gem.HTTP.Transport = gate
	gem.MaxRetries = 1
	cfg, _ := config.Load()
	pipe := &pipeline.Pipeline{Cfg: cfg, LLM: gem, Translator: translate.New(gem, translate.Options{Model: "m", ReviewModel: "m"})}
	r := &Runner{Paths: p, Store: st, Queue: Queue{Items: items}, Media: media, STT: groq, Pipe: pipe, Gate: gate,
		Log: testLog(), Now: clk.Now, Sleep: clk.Sleep,
		MaxRun: 55 * time.Minute, MaxWait: 40 * time.Minute}
	return &harness{r: r, clk: clk, media: media, groq: groq, st: st, p: p}
}

func items(durs ...int) []Item {
	var out []Item
	for i, d := range durs {
		out = append(out, Item{ID: fmt.Sprintf("vid%02d", i), Title: "Video", Channel: "Chan", TopicID: 2, DurationSec: d})
	}
	return out
}

func stage(h *harness, id string) string {
	var s string
	h.st.View(func(st *State) {
		if v := st.Videos[id]; v != nil {
			s = v.Stage
		}
	})
	return s
}

func TestRunStaysInsideGroqQuotaAndFinishesVideos(t *testing.T) {
	// 20 videos of 10-25 minutes: far more than one day of free audio.
	var durs []int
	for i := 0; i < 20; i++ {
		durs = append(durs, 600+i*45)
	}
	h := newHarness(t, items(durs...), nil)
	sum, err := h.r.Run(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if sum.Transcribed == 0 || sum.Processed != sum.Transcribed {
		t.Fatalf("summary %+v", sum)
	}
	// One 55-minute run can use the full hour bucket plus what refills while it runs.
	if h.groq.audio > 1800+0.5*float64((55+25)*60) {
		t.Fatalf("used %v s of audio in one run", h.groq.audio)
	}
	if h.groq.audio > 7200 {
		t.Fatal("over the daily quota")
	}
	// Results exist and audio temp folders are gone.
	for i := 0; i < sum.Transcribed; i++ {
		id := fmt.Sprintf("vid%02d", i)
		if s := stage(h, id); s != StageReady {
			t.Fatalf("%s stage %q", id, s)
		}
		var res Result
		if err := readJSON(h.p.Result(id), &res); err != nil {
			t.Fatal(err)
		}
		if len(res.EN.Cues) == 0 || len(res.VI.Lines) != len(res.EN.Cues) || res.Analysis.CEFR == "" || len(res.Analysis.Embedding) != 768 {
			t.Fatalf("bad result for %s: cues %d lines %d", id, len(res.EN.Cues), len(res.VI.Lines))
		}
		last := res.EN.Cues[len(res.EN.Cues)-1]
		if last.End > float64(durs[i])+1 || last.End < float64(durs[i])-60 {
			t.Fatalf("%s: last cue at %.1f for a %d s video (chunk offsets wrong?)", id, last.End, durs[i])
		}
		if _, err := os.Stat(filepath.Join(h.p.VideoDir(id), "parts")); !os.IsNotExist(err) {
			t.Fatalf("%s: chunk parts left behind", id)
		}
	}
	for _, d := range h.media.tmpDir {
		if _, err := os.Stat(d); !os.IsNotExist(err) {
			t.Fatalf("audio temp dir kept: %s", d)
		}
	}

	// Keep running hourly for two days: never a daily 429, never more than the buckets allow.
	for hour := 0; hour < 48; hour++ {
		h.clk.Sleep(context.Background(), time.Hour)
		if _, err := h.r.Run(context.Background()); err != nil {
			t.Fatal(err)
		}
	}
	elapsed := h.clk.Now().Sub(time.Date(2026, 12, 18, 15, 0, 0, 0, time.UTC))
	maxAudio := 7200 + 7200*elapsed.Hours()/24
	if h.groq.audio > maxAudio {
		t.Fatalf("used %.0f s, quota allows %.0f", h.groq.audio, maxAudio)
	}
	var limited int
	h.st.View(func(st *State) {
		for _, d := range st.Days {
			limited += d.RateLimited
		}
	})
	if limited != 0 {
		t.Fatalf("hit Groq's rate limit %d times; the local buckets should prevent that", limited)
	}
	var done int
	for i := range durs {
		if stage(h, fmt.Sprintf("vid%02d", i)) == StageReady {
			done++
		}
	}
	if done != len(durs) {
		// 20 videos ≈ 5.7 h of audio; 7200 s/day for ~2 days is enough.
		t.Fatalf("only %d of %d done after two days (audio %.0f s)", done, len(durs), h.groq.audio)
	}
}

func TestRunSkipsShortsAndRetriesFailures(t *testing.T) {
	h := newHarness(t, items(300, 300, 300), nil)
	h.media.short["vid00"] = true
	h.media.fail["vid01"] = errors.New("network down")
	h.r.MaxVideos = 10
	for i := 0; i < 4; i++ {
		if _, err := h.r.Run(context.Background()); err != nil {
			t.Fatal(err)
		}
		h.clk.Sleep(context.Background(), time.Hour)
	}
	if s := stage(h, "vid00"); s != StageSkipped {
		t.Fatalf("short: %q", s)
	}
	if s := stage(h, "vid01"); s != StageFailed {
		t.Fatalf("failing video: %q", s)
	}
	if s := stage(h, "vid02"); s != StageReady {
		t.Fatalf("good video: %q", s)
	}
}

func TestGroqTransientErrorRetried(t *testing.T) {
	h := newHarness(t, items(300), nil)
	h.groq.failNext = 1
	if _, err := h.r.Run(context.Background()); err != nil {
		t.Fatal(err)
	}
	if s := stage(h, "vid00"); s != StageReady {
		t.Fatalf("stage %q", s)
	}
}

func TestGroqDailyLimitStopsRun(t *testing.T) {
	h := newHarness(t, items(1200, 1200, 1200), nil)
	h.groq.day = NewBucket(7200, 24*time.Hour, h.clk.Now())
	h.groq.day.Take(h.clk.Now(), 6500) // someone else used most of today's quota
	sum, err := h.r.Run(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if sum.Transcribed != 0 || !strings.Contains(sum.StopReason, "groq") {
		t.Fatalf("summary %+v", sum)
	}
	var blocked time.Time
	var attempts int
	h.st.View(func(st *State) {
		blocked = st.GroqBlockedUntil
		if v := st.Videos["vid00"]; v != nil {
			attempts = v.Attempts
		}
	})
	if !blocked.After(h.clk.Now()) || attempts != 0 {
		t.Fatalf("blocked %v attempts %d", blocked, attempts)
	}
	// Chunks already transcribed survive for the next run.
	parts, _ := filepath.Glob(filepath.Join(h.p.VideoDir("vid00"), "parts", "*.json"))
	if len(parts) == 0 {
		t.Fatal("finished chunks should be kept")
	}
	h.clk.Sleep(context.Background(), 20*time.Hour)
	calls := h.groq.calls
	if _, err := h.r.Run(context.Background()); err != nil {
		t.Fatal(err)
	}
	if stage(h, "vid00") != StageReady {
		t.Fatalf("vid00 not finished: %q", stage(h, "vid00"))
	}
	if h.groq.calls-calls >= 2+2+2 {
		t.Fatalf("kept chunks were transcribed again (%d calls)", h.groq.calls-calls)
	}
}

func TestGeminiQuotaLeavesVideoTranscribed(t *testing.T) {
	limit := 0
	h := newHarness(t, items(300), &limit)
	if _, err := h.r.Run(context.Background()); err != nil {
		t.Fatal(err)
	}
	var v VideoState
	h.st.View(func(st *State) { v = *st.Videos["vid00"] })
	if v.Stage != StageTranscribed || v.ProcessAttempts != 0 {
		t.Fatalf("state %+v", v)
	}
	// Next Pacific day, quota back.
	limit = 1000
	h.clk.Sleep(context.Background(), 24*time.Hour)
	h.r.triedProcess = nil
	if _, err := h.r.Run(context.Background()); err != nil {
		t.Fatal(err)
	}
	if s := stage(h, "vid00"); s != StageReady {
		t.Fatalf("stage %q", s)
	}
}

func TestLockIsExclusive(t *testing.T) {
	p := Paths{Root: t.TempDir()}
	rel, err := Lock(p)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := Lock(p); !errors.Is(err, ErrLocked) {
		t.Fatalf("second lock: %v", err)
	}
	rel()
	rel2, err := Lock(p)
	if err != nil {
		t.Fatal(err)
	}
	rel2()
}

func TestStateSurvivesReopen(t *testing.T) {
	now := time.Date(2026, 12, 18, 0, 0, 0, 0, time.UTC)
	st, p := newTestStore(t, now)
	_ = st.Do(func(s *State) {
		s.Video("abc").Stage = StageReady
		s.GroqDay.Take(now, 1000)
	})
	st2, err := OpenStore(p, DefaultLimits, now)
	if err != nil {
		t.Fatal(err)
	}
	st2.View(func(s *State) {
		if s.Videos["abc"].Stage != StageReady || s.GroqDay.Now(now) != 6200 {
			t.Fatalf("reopened state %+v %v", s.Videos["abc"], s.GroqDay.Now(now))
		}
	})
}

func testLog() *slog.Logger {
	if os.Getenv("BATCH_TEST_LOG") != "" {
		return slog.New(slog.NewTextHandler(os.Stderr, nil))
	}
	return slog.New(slog.NewTextHandler(io.Discard, nil))
}

func TestOfflineCostsNoAttempt(t *testing.T) {
	h := newHarness(t, items(300), nil)
	h.media.offline = true
	for i := 0; i < 5; i++ {
		sum, err := h.r.Run(context.Background())
		if err != nil || !strings.Contains(sum.StopReason, "offline") {
			t.Fatalf("%+v %v", sum, err)
		}
	}
	var v *VideoState
	h.st.View(func(st *State) { v = st.Videos["vid00"] })
	if v != nil && (v.Attempts != 0 || v.Stage != "") {
		t.Fatalf("offline runs should not use attempts: %+v", v)
	}
	h.media.offline = false
	if _, err := h.r.Run(context.Background()); err != nil {
		t.Fatal(err)
	}
	if s := stage(h, "vid00"); s != StageReady {
		t.Fatalf("stage %q", s)
	}
}

func TestGeminiGateTokensPerMinute(t *testing.T) {
	clk := &clock{t: time.Date(2026, 12, 18, 12, 0, 0, 0, time.UTC)}
	st, _ := newTestStore(t, clk.Now())
	rt := &countRT{}
	g := &GeminiGate{Store: st, PerDay: 100, MinInterval: time.Second, TokensPerMinute: 10_000, Base: rt, Now: clk.Now, Sleep: clk.Sleep}
	c := &http.Client{Transport: g}
	body := `{"generationConfig":{"maxOutputTokens":1000},"x":"` + strings.Repeat("a", 4*3000) + `"}` // ~4000 tokens
	start := clk.Now()
	for i := 0; i < 5; i++ {
		resp, err := c.Post("https://x/v1beta/models/m:generateContent", "application/json", strings.NewReader(body))
		if err != nil || resp.StatusCode != 200 {
			t.Fatal(resp, err)
		}
	}
	// 2 fit per minute: calls 3 and 5 each wait for the window to slide.
	if el := clk.Now().Sub(start); el < 2*time.Minute || el > 2*time.Minute+10*time.Second {
		t.Fatalf("5 calls of ~4K tokens under 10K TPM took %v", el)
	}
}

func TestBarePunctuationIsRestored(t *testing.T) {
	h := newHarness(t, items(300), nil)
	h.groq.bare = true
	if _, err := h.r.Run(context.Background()); err != nil {
		t.Fatal(err)
	}
	var res Result
	if err := readJSON(h.p.Result("vid00"), &res); err != nil {
		t.Fatalf("no result (stage %q): %v", stage(h, "vid00"), err)
	}
	long := 0
	for _, c := range res.EN.Cues {
		if len(c.Text) > 60 {
			long++
		}
	}
	if len(res.EN.Cues) < 50 || long > 0 {
		t.Fatalf("cues %d, too long %d: punctuation not restored before cutting", len(res.EN.Cues), long)
	}
	if _, err := os.Stat(filepath.Join(h.p.VideoDir("vid00"), "punct.json")); !os.IsNotExist(err) {
		t.Fatal("punct cache should be removed once the result exists")
	}
}
