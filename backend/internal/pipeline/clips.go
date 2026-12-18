package pipeline

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"regexp"
	"sort"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/hibiken/asynq"

	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/segment"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// Clips step (runs after a video is published): an LLM picks a few self-contained
// 20-60 s moments, code validates them against the cue track, and they are stored
// for the Clips tab. Clips are 16:9 ranges of the long video, never Shorts.

// TaskClipVideo picks clips for one ready video.
const TaskClipVideo = "video:clips"

// Clip rules (product: "Clips = 16:9 segments (20-60 s) cut from long videos").
const (
	MinClipSec      = 20.0
	MaxClipSec      = 60.0
	MaxClipsPerVid  = 5
	maxClipTitleLen = 70
	ClipsPromptVer  = "clips1"
)

const clipsSystem = `You pick short clips from an English video for a language-learning app.
A clip is a continuous range of subtitle lines that a learner watches on its own, in a
vertical feed, without having seen the rest of the video.

Pick 1 to 5 clips. Each clip must:
- last between 20 and 60 seconds (use the times given; aim for 25-45 s);
- start at the beginning of a sentence and end at the end of a sentence (complete sentences only);
- be self-contained and interesting on its own: a mini-story, a surprising fact, a clear insight,
  a joke with its punchline, a strong opinion with its reason;
- make sense without context (no "as I said earlier", no unexplained "this" or "he" at the start);
- NOT be the intro, the outro, a sponsor read, an ad, a call to subscribe/like/comment, or a channel plug;
- not overlap another clip.
Prefer fewer, better clips over filling the quota. If nothing qualifies, return an empty list.

Return JSON: {"clips":[{"first":12,"last":19,"title":"...","score":0.8}]}
- first / last: the ids in [brackets] of the first and last subtitle line of the clip (inclusive);
- title: a short English hook for the clip, at most 60 characters, no quotes, no emoji, no clickbait;
- score: 0 to 1, how good the clip is for a learner (interest x clarity x self-containedness).`

var clipsSchema = map[string]any{
	"type": "OBJECT",
	"properties": map[string]any{
		"clips": map[string]any{
			"type": "ARRAY",
			"items": map[string]any{
				"type": "OBJECT",
				"properties": map[string]any{
					"first": map[string]any{"type": "INTEGER"},
					"last":  map[string]any{"type": "INTEGER"},
					"title": map[string]any{"type": "STRING"},
					"score": map[string]any{"type": "NUMBER"},
				},
				"required": []string{"first", "last", "title", "score"},
			},
		},
	},
	"required": []string{"clips"},
}

// ClipPick is one clip as proposed by the model (before validation).
type ClipPick struct {
	First int     `json:"first"`
	Last  int     `json:"last"`
	Title string  `json:"title"`
	Score float64 `json:"score"`
}

// Rejection says why a proposed clip was dropped (logged, and used by tests).
type Rejection struct {
	Pick   ClipPick
	Reason string
}

var (
	reSentenceEnd = regexp.MustCompile(`[.!?…]["'”’)\]]*$`)
	// Phrases that mark sponsor reads, ads and channel plugs: never a clip.
	promoPhrases = []string{
		"sponsor", "brought to you by", "promo code", "use code", "discount code", "link in the description",
		"link below", "description below", "subscribe to", "and subscribe", "please subscribe", "hit the bell",
		"notification bell", "like and share", "patreon", "check out my", "my merch", "free trial", "affiliate link",
	}
)

// endsSentence reports whether a cue's text ends a sentence.
func endsSentence(t string) bool { return reSentenceEnd.MatchString(strings.TrimSpace(t)) }

// startsSentence reports whether a cue's text can open a sentence: it begins with an
// upper-case letter, a digit or an opening quote.
func startsSentence(t string) bool {
	t = strings.TrimLeft(strings.TrimSpace(t), `"'“‘(¿¡-–— `)
	r, _ := utf8.DecodeRuneInString(t)
	return unicode.IsUpper(r) || unicode.IsDigit(r)
}

// ValidateClips turns model picks into clips that obey the rules, best first: known
// cue ids in order, complete sentences at both ends, 20-60 s, no promo, no overlap,
// at most MaxClipsPerVid. Picks are considered by descending score so an overlap
// keeps the better clip. The result is sorted by start time.
func ValidateClips(cues []segment.Cue, picks []ClipPick) ([]store.ClipDraft, []Rejection) {
	pos := make(map[int]int, len(cues)) // cue id -> index
	for i, c := range cues {
		pos[c.ID] = i
	}
	order := append([]ClipPick(nil), picks...)
	sort.SliceStable(order, func(i, j int) bool { return order[i].Score > order[j].Score })

	var out []store.ClipDraft
	var rejected []Rejection
	type span struct{ a, b int }
	var taken []span
	reject := func(p ClipPick, why string) { rejected = append(rejected, Rejection{Pick: p, Reason: why}) }
	for _, p := range order {
		a, okA := pos[p.First]
		b, okB := pos[p.Last]
		switch {
		case !okA || !okB:
			reject(p, "unknown cue id")
			continue
		case b < a:
			reject(p, "last before first")
			continue
		}
		start, end := cues[a].Start, cues[b].End
		dur := end - start
		switch {
		case dur < MinClipSec:
			reject(p, fmt.Sprintf("too short (%.1fs)", dur))
			continue
		case dur > MaxClipSec:
			reject(p, fmt.Sprintf("too long (%.1fs)", dur))
			continue
		case a > 0 && !endsSentence(cues[a-1].Text):
			reject(p, "starts mid-sentence")
			continue
		case !startsSentence(cues[a].Text):
			reject(p, "starts mid-sentence")
			continue
		case !endsSentence(cues[b].Text):
			reject(p, "ends mid-sentence")
			continue
		}
		var sb strings.Builder
		for _, c := range cues[a : b+1] {
			sb.WriteString(strings.ToLower(c.Text))
			sb.WriteByte(' ')
		}
		if promo := containsAny(sb.String(), promoPhrases); promo != "" {
			reject(p, "promo: "+promo)
			continue
		}
		overlap := false
		for _, t := range taken {
			if a <= t.b && b >= t.a {
				overlap = true
				break
			}
		}
		if overlap {
			reject(p, "overlaps a better clip")
			continue
		}
		if len(out) == MaxClipsPerVid {
			reject(p, "over the per-video limit")
			continue
		}
		taken = append(taken, span{a, b})
		out = append(out, store.ClipDraft{
			StartSec: round2(start), EndSec: round2(end), FirstCue: cues[a].ID, LastCue: cues[b].ID,
			Title: cleanTitle(p.Title, cues[a].Text), Quality: float32(math.Max(0, math.Min(1, p.Score))),
		})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].StartSec < out[j].StartSec })
	return out, rejected
}

func containsAny(s string, phrases []string) string {
	for _, p := range phrases {
		if strings.Contains(s, p) {
			return p
		}
	}
	return ""
}

func round2(x float64) float32 { return float32(math.Round(x*100) / 100) }

// cleanTitle makes the model's hook one short line; an empty one falls back to the
// clip's first sentence.
func cleanTitle(title, firstLine string) string {
	t := strings.Join(strings.Fields(strings.Trim(title, " \"'“”‘’")), " ")
	if t == "" {
		t = strings.Join(strings.Fields(firstLine), " ")
	}
	if utf8.RuneCountInString(t) > maxClipTitleLen {
		r := []rune(t)[:maxClipTitleLen-1]
		cut := strings.LastIndex(string(r), " ")
		if cut > maxClipTitleLen/2 {
			r = []rune(string(r)[:cut])
		}
		t = strings.TrimRight(string(r), " ,;:-") + "…"
	}
	return t
}

// clipsPrompt lists the cues with ids and times for the model.
func clipsPrompt(v store.VideoForPipeline, cues []segment.Cue) string {
	var sb strings.Builder
	fmt.Fprintf(&sb, "Title: %s\nChannel: %s\nDuration: %ds\n\nSubtitle lines ([id] start-end seconds: text):\n", v.Title, v.ChannelTitle, v.DurationSec)
	for _, c := range cues {
		fmt.Fprintf(&sb, "[%d] %.1f-%.1f: %s\n", c.ID, c.Start, c.End, strings.TrimSpace(c.Text))
	}
	return sb.String()
}

// PickClips asks the model for clips and validates them. A video too short for a clip
// returns no clips without calling the model.
func (p *Pipeline) PickClips(ctx context.Context, v store.VideoForPipeline, cues []segment.Cue) ([]store.ClipDraft, string, error) {
	if len(cues) == 0 || cues[len(cues)-1].End-cues[0].Start < MinClipSec {
		return nil, "", nil
	}
	resp, err := p.LLM.Generate(ctx, llm.Request{
		Model: p.Cfg.ClassifyModel, System: clipsSystem, Prompt: clipsPrompt(v, cues),
		JSON: true, Schema: clipsSchema, Temperature: 0.4, MaxTokens: 2048,
	})
	if err != nil {
		return nil, "", fmt.Errorf("pick clips: %w", err)
	}
	var out struct {
		Clips []ClipPick `json:"clips"`
	}
	if err := llm.DecodeJSON(resp.Text, &out); err != nil {
		return nil, "", fmt.Errorf("decode clips: %w", err)
	}
	drafts, rejected := ValidateClips(cues, out.Clips)
	if len(rejected) > 0 && p.Log != nil {
		reasons := make([]string, len(rejected))
		for i, r := range rejected {
			reasons[i] = fmt.Sprintf("%d-%d: %s", r.Pick.First, r.Pick.Last, r.Reason)
		}
		p.Log.Info("clip picks rejected", "video", v.ID, "kept", len(drafts), "rejected", reasons)
	}
	return drafts, resp.Model + "/" + ClipsPromptVer, nil
}

// ProcessClips picks and stores the clips of one published video. Re-running it
// replaces the video's clips (ranges kept by the new run keep their ids).
func (p *Pipeline) ProcessClips(ctx context.Context, videoID string) error {
	tr, err := p.Store.GetTrack(ctx, videoID, "en")
	if errors.Is(err, store.ErrNotFound) {
		return fmt.Errorf("%w: no english track", asynq.SkipRetry)
	}
	if err != nil {
		return err
	}
	if tr.Status != "published" {
		return nil // clips only come from published subtitles; publishing enqueues this again
	}
	v, err := p.Store.GetVideoForPipeline(ctx, videoID)
	if err != nil {
		return err
	}
	var cues []segment.Cue
	if err := json.Unmarshal(tr.Cues, &cues); err != nil {
		return fmt.Errorf("%w: cues: %v", asynq.SkipRetry, err)
	}
	drafts, model, err := p.PickClips(ctx, v, cues)
	if err != nil {
		return err
	}
	ids, err := p.Store.ReplaceClips(ctx, videoID, drafts, model)
	if err != nil {
		return err
	}
	if p.Log != nil {
		p.Log.Info("clips picked", "video", videoID, "clips", len(ids))
	}
	return nil
}

// EnqueueClips schedules clip picking for a published video.
func (p *Pipeline) EnqueueClips(ctx context.Context, videoID string) error {
	b, _ := json.Marshal(VideoPayload{VideoID: videoID})
	_, err := p.Queue.EnqueueContext(ctx, asynq.NewTask(TaskClipVideo, b),
		asynq.Queue(QueueLow), asynq.Unique(15*time.Minute), asynq.MaxRetry(3), asynq.Timeout(5*time.Minute))
	if errors.Is(err, asynq.ErrTaskIDConflict) || errors.Is(err, asynq.ErrDuplicateTask) {
		return nil
	}
	return err
}

func (p *Pipeline) handleClips(ctx context.Context, t *asynq.Task) error {
	var pl VideoPayload
	if err := json.Unmarshal(t.Payload(), &pl); err != nil {
		return fmt.Errorf("%w: %v", asynq.SkipRetry, err)
	}
	return p.ProcessClips(ctx, pl.VideoID)
}
