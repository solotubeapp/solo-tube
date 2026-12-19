// Package batch runs the subtitle pipeline on one home machine without Postgres or
// Redis: it picks videos from the channel sheet, transcribes them with Whisper
// large-v3 on Groq within the free quota, cuts, translates and checks the cues, and
// keeps every result as JSON files under one data folder. Results can later be loaded
// into the database (stctl import-batch).
//
// Data folder layout:
//
//	.env                     keys (GROQ_API_KEY, GEMINI_API_KEY, YOUTUBE_API_KEY), chmod 600
//	queue.json               ordered list of selected videos (batch select)
//	state.json               per-video stage + quota buckets + daily stats
//	videos/<id>/transcript.json   Whisper output (words + segments)
//	videos/<id>/result.json       EN cues, VI lines, QA, level/topics/tags/embedding
//	logs/batch-YYYY-MM-DD.log     JSON logs (14 days kept)
//
// Audio is downloaded to a temp folder and deleted as soon as the transcript exists.
package batch

import (
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"sync"
	"syscall"
	"time"
)

// Stages of a video.
const (
	StageTranscribed = "transcribed"  // transcript saved, waiting for translation
	StageReady       = "ready"        // passed QA
	StageReview      = "needs_review" // processed, QA below threshold
	StageSkipped     = "skipped"      // permanent problem (private, Short, no speech ...)
	StageFailed      = "failed"       // gave up after repeated errors
)

// MaxAttempts is how often a video is tried (per step) before it is marked failed.
const MaxAttempts = 3

// VideoState is the progress of one video.
type VideoState struct {
	Stage           string    `json:"stage"`
	Attempts        int       `json:"attempts,omitempty"`         // transcription attempts
	ProcessAttempts int       `json:"process_attempts,omitempty"` // translation attempts
	LastError       string    `json:"last_error,omitempty"`
	AudioSec        float64   `json:"audio_sec,omitempty"`
	Source          string    `json:"source,omitempty"`      // captions | whisper
	NoCaptions      bool      `json:"no_captions,omitempty"` // creator captions tried, none in English
	CaptionFails    int       `json:"caption_fails,omitempty"`
	UpdatedAt       time.Time `json:"updated_at"`
}

// Bucket is a token bucket: Level refills at PerSec up to Cap. Groq reports its
// limits this way (a request comes back 86400/100 s after it was spent).
type Bucket struct {
	Cap    float64   `json:"cap"`
	PerSec float64   `json:"per_sec"`
	Level  float64   `json:"level"`
	At     time.Time `json:"at"`
}

// NewBucket returns a full bucket that refills completely over period.
func NewBucket(capacity float64, period time.Duration, now time.Time) Bucket {
	return Bucket{Cap: capacity, PerSec: capacity / period.Seconds(), Level: capacity, At: now}
}

// Now is the level at time t.
func (b Bucket) Now(t time.Time) float64 {
	if t.Before(b.At) {
		return b.Level
	}
	return math.Min(b.Cap, b.Level+t.Sub(b.At).Seconds()*b.PerSec)
}

// Take spends n at time t (the level may go negative; it then has to refill first).
func (b *Bucket) Take(t time.Time, n float64) {
	b.Level = b.Now(t) - n
	b.At = t
}

// Set records a level reported by the provider.
func (b *Bucket) Set(t time.Time, level float64) {
	b.Level = math.Min(b.Cap, level)
	b.At = t
}

// Wait is how long until n is available (0 if it already is, +Inf if never).
func (b Bucket) Wait(t time.Time, n float64) time.Duration {
	if n > b.Cap {
		return time.Duration(math.MaxInt64)
	}
	have := b.Now(t)
	if have >= n {
		return 0
	}
	if b.PerSec <= 0 {
		return time.Duration(math.MaxInt64)
	}
	return time.Duration((n - have) / b.PerSec * float64(time.Second))
}

// DayStat counts one local day's work.
type DayStat struct {
	AudioSec     float64 `json:"audio_sec"`
	GroqRequests int     `json:"groq_requests"`
	Transcribed  int     `json:"transcribed"`
	Ready        int     `json:"ready"`
	NeedsReview  int     `json:"needs_review"`
	Skipped      int     `json:"skipped"`
	Failed       int     `json:"failed"`
	GeminiCalls  int     `json:"gemini_calls"`
	GeminiTokens int     `json:"gemini_tokens"`
	RateLimited  int     `json:"rate_limited"`
}

// GeminiDay counts generateContent requests in the provider's quota day (Pacific time).
type GeminiDay struct {
	Day       string `json:"day"`
	Requests  int    `json:"requests"`
	Exhausted bool   `json:"exhausted"`
}

// State is everything that survives between runs.
type State struct {
	Videos map[string]*VideoState `json:"videos"`
	// Groq free tier: audio seconds per hour, audio seconds per day, requests per day.
	GroqHour         Bucket              `json:"groq_hour"`
	GroqDay          Bucket              `json:"groq_day"`
	GroqReq          Bucket              `json:"groq_requests"`
	GroqBlockedUntil time.Time           `json:"groq_blocked_until,omitempty"`
	Gemini           GeminiDay           `json:"gemini"`
	Days             map[string]*DayStat `json:"days"`
	LastRun          time.Time           `json:"last_run"`
}

// Limits are the free-tier quotas the run stays within.
type Limits struct {
	GroqAudioPerHour float64 // seconds (header x-ratelimit-limit-audio-seconds)
	GroqAudioPerDay  float64 // seconds (docs: ASD)
	GroqRequestsDay  float64
	GeminiPerDay     int // generateContent requests per day (all models share the count here)
	GeminiPerMinute  int
}

// DefaultLimits are Groq's and Gemini's free-tier limits measured on this account
// (Groq headers 2026-12-18: 1800 audio s/h, 100 requests/day; docs: 7200 audio s/day;
// AI Studio: Gemini 3.1 Flash-Lite 15 RPM, 500 RPD). Kept a little under the caps.
var DefaultLimits = Limits{GroqAudioPerHour: 1800, GroqAudioPerDay: 7200, GroqRequestsDay: 100, GeminiPerDay: 480, GeminiPerMinute: 12}

func newState(l Limits, now time.Time) *State {
	return &State{
		Videos:   map[string]*VideoState{},
		GroqHour: NewBucket(l.GroqAudioPerHour, time.Hour, now),
		GroqDay:  NewBucket(l.GroqAudioPerDay, 24*time.Hour, now),
		GroqReq:  NewBucket(l.GroqRequestsDay, 24*time.Hour, now),
		Days:     map[string]*DayStat{},
	}
}

// Store guards the state file. All methods are safe for concurrent use.
type Store struct {
	mu    sync.Mutex
	path  string
	State *State
}

// Paths of the data folder.
type Paths struct{ Root string }

func (p Paths) Queue() string             { return filepath.Join(p.Root, "queue.json") }
func (p Paths) State() string             { return filepath.Join(p.Root, "state.json") }
func (p Paths) Env() string               { return filepath.Join(p.Root, ".env") }
func (p Paths) Logs() string              { return filepath.Join(p.Root, "logs") }
func (p Paths) Lock() string              { return filepath.Join(p.Root, ".lock") }
func (p Paths) VideoDir(id string) string { return filepath.Join(p.Root, "videos", id) }
func (p Paths) Transcript(id string) string {
	return filepath.Join(p.VideoDir(id), "transcript.json")
}
func (p Paths) Result(id string) string { return filepath.Join(p.VideoDir(id), "result.json") }

// OpenStore loads state.json (or starts a fresh one) and applies the limits to the buckets.
func OpenStore(p Paths, l Limits, now time.Time) (*Store, error) {
	s := &Store{path: p.State()}
	st := newState(l, now)
	if err := readJSON(p.State(), st); err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, fmt.Errorf("read state: %w", err)
	}
	if st.Videos == nil {
		st.Videos = map[string]*VideoState{}
	}
	if st.Days == nil {
		st.Days = map[string]*DayStat{}
	}
	// Limits can change between runs (flags); keep the levels, update caps and rates.
	setCap := func(b *Bucket, c float64, period time.Duration) {
		lvl := b.Now(now)
		b.Cap, b.PerSec = c, c/period.Seconds()
		b.Set(now, lvl)
	}
	setCap(&st.GroqHour, l.GroqAudioPerHour, time.Hour)
	setCap(&st.GroqDay, l.GroqAudioPerDay, 24*time.Hour)
	setCap(&st.GroqReq, l.GroqRequestsDay, 24*time.Hour)
	s.State = st
	return s, nil
}

// Do runs f with the state locked and saves the state afterwards.
func (s *Store) Do(f func(st *State)) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	f(s.State)
	return writeJSON(s.path, s.State)
}

// View runs f with the state locked, without saving.
func (s *Store) View(f func(st *State)) {
	s.mu.Lock()
	defer s.mu.Unlock()
	f(s.State)
}

// Day returns the stats of the local day of t, creating them.
func (st *State) Day(t time.Time) *DayStat {
	k := t.Local().Format("2006-01-02")
	d := st.Days[k]
	if d == nil {
		d = &DayStat{}
		st.Days[k] = d
	}
	return d
}

// Video returns the state of id, creating it.
func (st *State) Video(id string) *VideoState {
	v := st.Videos[id]
	if v == nil {
		v = &VideoState{}
		st.Videos[id] = v
	}
	return v
}

// writeJSON writes v atomically (temp file, fsync, rename), so a crash never leaves a
// half-written file.
func writeJSON(path string, v any) error {
	b, err := json.MarshalIndent(v, "", " ")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	f, err := os.CreateTemp(filepath.Dir(path), ".tmp-"+filepath.Base(path)+"-*")
	if err != nil {
		return err
	}
	tmp := f.Name()
	if _, err := f.Write(b); err != nil {
		f.Close()
		os.Remove(tmp)
		return err
	}
	if err := f.Sync(); err != nil {
		f.Close()
		os.Remove(tmp)
		return err
	}
	if err := f.Close(); err != nil {
		os.Remove(tmp)
		return err
	}
	return os.Rename(tmp, path)
}

func readJSON(path string, v any) error {
	b, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	return json.Unmarshal(b, v)
}

// Lock takes an exclusive lock on the data folder so two runs never overlap. The lock
// is released when the process exits, even on a crash.
func Lock(p Paths) (release func(), err error) {
	if err := os.MkdirAll(p.Root, 0o755); err != nil {
		return nil, err
	}
	f, err := os.OpenFile(p.Lock(), os.O_CREATE|os.O_RDWR, 0o644)
	if err != nil {
		return nil, err
	}
	if err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		f.Close()
		return nil, ErrLocked
	}
	return func() { _ = syscall.Flock(int(f.Fd()), syscall.LOCK_UN); f.Close() }, nil
}

// ErrLocked means another run holds the data folder.
var ErrLocked = errors.New("another batch run is in progress")
