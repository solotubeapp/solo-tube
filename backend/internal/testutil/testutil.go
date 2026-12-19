// Package testutil holds shared test fixtures: a fresh Postgres schema and Redis
// database per test, a seeded catalog, and fakes for the external services the
// backend calls (the LLM and the YouTube Data API). Nothing here talks to a real
// network service.
package testutil

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/redis/go-redis/v9"

	"github.com/solotubeapp/solo-tube/backend/internal/db"
	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/youtube"
)

// Env is a migrated, empty database and a flushed Redis database.
type Env struct {
	Store    *store.Store
	Pool     *pgxpool.Pool
	Redis    *redis.Client
	DBURL    string
	RedisURL string

	t testing.TB
}

// URLs returns TEST_DATABASE_URL and TEST_REDIS_URL, skipping the test when either is unset.
func URLs(t testing.TB) (dbURL, redisURL string) {
	t.Helper()
	dbURL, redisURL = os.Getenv("TEST_DATABASE_URL"), os.Getenv("TEST_REDIS_URL")
	if dbURL == "" || redisURL == "" {
		t.Skip("TEST_DATABASE_URL / TEST_REDIS_URL not set")
	}
	return dbURL, redisURL
}

// DB drops and recreates the public schema, applies the migrations and flushes Redis.
// Tests using it must not run in parallel with other database tests (go test -p 1).
func DB(t testing.TB) *Env {
	t.Helper()
	dbURL, redisURL := URLs(t)
	ctx := context.Background()
	reset, err := pgx.Connect(ctx, dbURL)
	Must(t, err)
	_, err = reset.Exec(ctx, `DROP SCHEMA public CASCADE; CREATE SCHEMA public;`)
	reset.Close(ctx)
	Must(t, err)
	Must(t, db.Migrate(ctx, dbURL))
	pool, err := db.Open(ctx, dbURL)
	Must(t, err)
	t.Cleanup(pool.Close)
	ropt, err := redis.ParseURL(redisURL)
	Must(t, err)
	rdb := redis.NewClient(ropt)
	Must(t, rdb.FlushDB(ctx).Err())
	t.Cleanup(func() { rdb.Close() })
	return &Env{Store: store.New(pool), Pool: pool, Redis: rdb, DBURL: dbURL, RedisURL: redisURL, t: t}
}

// Must fails the test on a non-nil error.
func Must(t testing.TB, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

// Seeded catalog ids.
const (
	ChannelID = "UCtest00000000000000000a"
)

// VideoIDs are the three ready videos SeedCatalog adds (newest first).
var VideoIDs = []string{"vid00000001", "vid00000002", "vid00000003"}

// SeedCatalog adds one channel (topic Tech) with three ready, subtitled videos.
func SeedCatalog(t testing.TB, st *store.Store) {
	t.Helper()
	ctx := context.Background()
	topic := int16(2)
	Must(t, st.UpsertChannel(ctx, store.Channel{ID: ChannelID, Title: "Test Channel", DefaultTopicID: &topic, UploadsPlaylistID: "UUtest"}))
	for i, id := range VideoIDs {
		_, err := st.UpsertVideoMeta(ctx, store.VideoMeta{ID: id, ChannelID: ChannelID, Title: "Video " + id,
			PublishedAt: time.Now().Add(-time.Duration(i) * time.Hour), DurationSec: 300}, "transcribed", "")
		Must(t, err)
		emb := make([]float32, 768)
		emb[i] = 1
		Must(t, st.SaveAnalysis(ctx, id, store.VideoAnalysis{Level: 5 + float32(i)/2, CEFR: "B1", WPM: 140,
			Features: map[string]any{}, Topics: map[int16]float32{2: 1}, Tags: map[string]float32{}, Embedding: emb}))
		score := float32(1)
		Must(t, st.SaveTrack(ctx, store.Track{VideoID: id, Lang: "en", Kind: "original", Source: "stt", ModelVersion: "t",
			Cues: json.RawMessage(`[{"i":1,"s":0,"e":2,"t":"Hello there, little zebra."},{"i":2,"s":2,"e":4,"t":"Bye now, my friend."}]`), CueCount: 2,
			QAScore: &score, QAIssues: json.RawMessage(`[]`), Status: "published"}))
		Must(t, st.SaveTrack(ctx, store.Track{VideoID: id, Lang: "vi", Kind: "translation", Source: "llm", ModelVersion: "t",
			Cues: json.RawMessage(`[{"i":1,"t":"Chào ngựa vằn."},{"i":2,"t":"Tạm biệt."}]`), CueCount: 2,
			QAScore: &score, QAIssues: json.RawMessage(`[]`), Status: "published"}))
		Must(t, st.SetVideoStatus(ctx, id, "ready", ""))
	}
}

// ---------------------------------------------------------------- LLM

// LLM is a scripted llm.Client. Handle answers Generate (nil: an empty JSON array);
// EmbedErr fails Embed. Every request is recorded.
type LLM struct {
	Handle   func(llm.Request) (llm.Response, error)
	EmbedErr error

	mu   sync.Mutex
	reqs []llm.Request
}

// Generate implements llm.Client.
func (f *LLM) Generate(_ context.Context, r llm.Request) (llm.Response, error) {
	f.mu.Lock()
	f.reqs = append(f.reqs, r)
	f.mu.Unlock()
	if f.Handle == nil {
		return llm.Response{Text: "[]", Model: "fake"}, nil
	}
	return f.Handle(r)
}

// Embed implements llm.Client: one 768-dimension unit vector per text.
func (f *LLM) Embed(_ context.Context, _ string, texts []string, dim int) ([][]float32, error) {
	if f.EmbedErr != nil {
		return nil, f.EmbedErr
	}
	out := make([][]float32, len(texts))
	for i := range texts {
		v := make([]float32, dim)
		v[0] = 1
		out[i] = v
	}
	return out, nil
}

// Requests returns the requests made so far whose system prompt contains marker ("" = all).
func (f *LLM) Requests(marker string) []llm.Request {
	f.mu.Lock()
	defer f.mu.Unlock()
	var out []llm.Request
	for _, r := range f.reqs {
		if strings.Contains(r.System, marker) {
			out = append(out, r)
		}
	}
	return out
}

// ---------------------------------------------------------------- YouTube

// YTChannel is a channel the fake YouTube API knows.
type YTChannel struct {
	ID, Handle, Title, Uploads string
	Subscribers, Videos        int64
	MadeForKids                bool
}

// YTVideo is a video the fake YouTube API knows. Zero values mean a public,
// embeddable, English, five-minute video.
type YTVideo struct {
	ID, ChannelID, Title string
	PublishedAt          time.Time
	Duration             string // ISO 8601; "" = PT5M
	Privacy              string // "" = public
	NotEmbeddable        bool
	Blocked              []string
	Views                int64
	Lang                 string
}

// YouTube is a fake YouTube Data API v3 (channels, playlistItems, videos).
type YouTube struct {
	Channels  map[string]YTChannel // by id and by @handle
	Playlists map[string][]string  // playlist id -> video ids, newest first
	Videos    map[string]YTVideo
	Fail      map[string]int // endpoint ("channels", "videos", ...) -> HTTP status to answer

	mu   sync.Mutex
	hits map[string]int
}

// Hits is how many calls an endpoint received.
func (y *YouTube) Hits(endpoint string) int {
	y.mu.Lock()
	defer y.mu.Unlock()
	return y.hits[endpoint]
}

// Client starts the fake server and returns a client for it.
func (y *YouTube) Client(t testing.TB) *youtube.Client {
	srv := httptest.NewServer(y)
	t.Cleanup(srv.Close)
	c := youtube.New("test-key")
	c.BaseURL = srv.URL
	return c
}

// ServeHTTP implements http.Handler.
func (y *YouTube) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	ep := strings.Trim(r.URL.Path, "/")
	y.mu.Lock()
	if y.hits == nil {
		y.hits = map[string]int{}
	}
	y.hits[ep]++
	y.mu.Unlock()
	if code := y.Fail[ep]; code != 0 {
		http.Error(w, `{"error":"scripted failure"}`, code)
		return
	}
	q := r.URL.Query()
	var items []any
	out := map[string]any{}
	switch ep {
	case "channels":
		key := q.Get("id")
		if key == "" {
			key = q.Get("forHandle")
		}
		if c, ok := y.Channels[key]; ok {
			items = append(items, map[string]any{
				"id": c.ID,
				"snippet": map[string]any{"title": c.Title, "customUrl": c.Handle, "description": "about " + c.Title,
					"thumbnails": map[string]any{"medium": map[string]string{"url": "https://i.example/" + c.ID + ".jpg"}}},
				"contentDetails": map[string]any{"relatedPlaylists": map[string]string{"uploads": c.Uploads}},
				"statistics":     map[string]string{"subscriberCount": itoa(c.Subscribers), "videoCount": itoa(c.Videos)},
				"status":         map[string]bool{"madeForKids": c.MadeForKids},
			})
		}
	case "playlistItems":
		ids := y.Playlists[q.Get("playlistId")]
		start := 0
		if p := q.Get("pageToken"); p != "" {
			start = atoi(p)
		}
		end := min(start+50, len(ids))
		for _, id := range ids[start:end] {
			items = append(items, map[string]any{"contentDetails": map[string]string{"videoId": id}})
		}
		if end < len(ids) {
			out["nextPageToken"] = itoa(int64(end))
		}
	case "videos":
		for _, id := range strings.Split(q.Get("id"), ",") {
			v, ok := y.Videos[id]
			if !ok {
				continue
			}
			dur, privacy := v.Duration, v.Privacy
			if dur == "" {
				dur = "PT5M"
			}
			if privacy == "" {
				privacy = "public"
			}
			lang := v.Lang
			if lang == "" {
				lang = "en"
			}
			cd := map[string]any{"duration": dur}
			if v.Blocked != nil {
				cd["regionRestriction"] = map[string]any{"blocked": v.Blocked}
			}
			items = append(items, map[string]any{
				"id": v.ID,
				"snippet": map[string]any{"channelId": v.ChannelID, "title": v.Title, "publishedAt": v.PublishedAt.UTC().Format(time.RFC3339),
					"liveBroadcastContent": "none", "defaultAudioLanguage": lang,
					"thumbnails": map[string]any{"high": map[string]string{"url": "https://i.example/" + v.ID + ".jpg"}}},
				"contentDetails": cd,
				"statistics":     map[string]string{"viewCount": itoa(v.Views), "likeCount": "1"},
				"status":         map[string]any{"privacyStatus": privacy, "embeddable": !v.NotEmbeddable},
			})
		}
	default:
		http.NotFound(w, r)
		return
	}
	out["items"] = items
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(out)
}

func itoa(n int64) string {
	b, _ := json.Marshal(n)
	return string(b)
}

func atoi(s string) int {
	n := 0
	for _, c := range s {
		n = n*10 + int(c-'0')
	}
	return n
}

var (
	reTranslateRange = regexp.MustCompile(`cue ids into \w+: (\d+) to (\d+)`)
	reTranslateLine  = regexp.MustCompile(`(?m)^(\d+) \| [\d.]+ \| (.*)$`)
	reExplainIDs     = regexp.MustCompile(`line ids separately: ([\d, ]+)\.`)
)

// ExplainItem is a well-formed AI explain answer for one subtitle line.
func ExplainItem(id int) map[string]any {
	return map[string]any{
		"id": id, "meaning": "Ý chính của câu " + strconv.Itoa(id) + ".",
		"points": []any{map[string]any{"term": "zebra", "kind": "word", "explain": "con ngựa vằn",
			"example": map[string]any{"en": "A zebra runs.", "tr": "Ngựa vằn chạy."}}},
		"tip": "Mẹo nhỏ.", "suggestions": []any{"Give me 2 more examples"},
	}
}

// Gemini starts a fake Gemini generateContent endpoint answering with handle (the
// request's system instruction and first user text become llm.Request.System and
// Prompt). A handler error becomes HTTP status 500, or the status of an *HTTPError.
func Gemini(t testing.TB, handle func(llm.Request) (llm.Response, error)) *httptest.Server {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			SystemInstruction struct {
				Parts []struct{ Text string } `json:"parts"`
			} `json:"systemInstruction"`
			Contents []struct {
				Parts []struct{ Text string } `json:"parts"`
			} `json:"contents"`
		}
		_ = json.NewDecoder(r.Body).Decode(&req)
		var lr llm.Request
		if len(req.SystemInstruction.Parts) > 0 {
			lr.System = req.SystemInstruction.Parts[0].Text
		}
		if len(req.Contents) > 0 && len(req.Contents[0].Parts) > 0 {
			lr.Prompt = req.Contents[0].Parts[0].Text
		}
		out, err := handle(lr)
		if err != nil {
			code := http.StatusInternalServerError
			if he, ok := err.(*HTTPError); ok {
				code = he.Status
			}
			w.WriteHeader(code)
			_, _ = w.Write([]byte(err.Error()))
			return
		}
		_ = json.NewEncoder(w).Encode(map[string]any{
			"candidates":    []any{map[string]any{"content": map[string]any{"parts": []any{map[string]any{"text": out.Text}}}, "finishReason": "STOP"}},
			"usageMetadata": map[string]any{"promptTokenCount": 10, "candidatesTokenCount": 5},
			"modelVersion":  "fake-gemini",
		})
	}))
	t.Cleanup(srv.Close)
	return srv
}

// HTTPError makes the fake Gemini answer with a status and body.
type HTTPError struct {
	Status int
	Body   string
}

func (e *HTTPError) Error() string { return e.Body }

// GeminiDailyQuota is Gemini's answer when a model's per-day quota is used up.
var GeminiDailyQuota = &HTTPError{Status: http.StatusTooManyRequests, Body: `{"error":{"code":429,"message":"Quota exceeded","status":"RESOURCE_EXHAUSTED","details":[{"@type":"type.googleapis.com/google.rpc.QuotaFailure","violations":[{"quotaId":"GenerateRequestsPerDayPerProjectPerModel-FreeTier"}]}]}}`}

// Answer is a plausible model answer for each prompt the pipeline sends: translations
// ("VI:" + the English line), an empty review, a Tech/B1 classification, no clips,
// the transcript back with a full stop for punctuation, and no dictionary entries.
func Answer(r llm.Request) (llm.Response, error) {
	resp := func(text string) (llm.Response, error) {
		return llm.Response{Text: text, Model: "fake", Usage: llm.Usage{Prompt: 10, Output: 5}}, nil
	}
	switch {
	case strings.Contains(r.System, "senior editor"):
		return resp("[]")
	case strings.Contains(r.System, "You label English videos"):
		return resp(`{"topics":[{"slug":"tech","weight":0.8},{"slug":"tv","weight":0.2}],"tags":[{"slug":"ai","weight":0.9},{"slug":"nope","weight":1}],"level":6,"why":"test"}`)
	case strings.Contains(r.System, "You pick short clips"):
		return resp(`{"clips":[]}`)
	case strings.Contains(r.System, "restore punctuation"):
		return resp(strings.TrimSpace(r.Prompt) + ".")
	}
	if m := reExplainIDs.FindStringSubmatch(r.Prompt); m != nil {
		var items []any
		for _, f := range strings.Split(m[1], ", ") {
			id, _ := strconv.Atoi(f)
			items = append(items, ExplainItem(id))
		}
		b, _ := json.Marshal(items)
		return resp(string(b))
	}
	if strings.Contains(r.Prompt, "The learner's question:") {
		return resp(`{"answer":"Trả lời.","examples":[{"en":"Ex.","tr":"Ví dụ."}],"suggestions":["More?"]}`)
	}
	if m := reTranslateRange.FindStringSubmatch(r.Prompt); m != nil {
		lo, _ := strconv.Atoi(m[1])
		hi, _ := strconv.Atoi(m[2])
		en := map[int]string{}
		for _, l := range reTranslateLine.FindAllStringSubmatch(r.Prompt, -1) {
			id, _ := strconv.Atoi(l[1])
			en[id] = l[2]
		}
		var items []map[string]any
		for id := lo; id <= hi; id++ {
			items = append(items, map[string]any{"id": id, "en": en[id], "tr": "Bản dịch số " + strconv.Itoa(id)})
		}
		b, _ := json.Marshal(items)
		return resp(string(b))
	}
	return resp("[]")
}
