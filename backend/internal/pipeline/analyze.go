package pipeline

import (
	"context"
	"fmt"
	"math"
	"strconv"
	"strings"

	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/segment"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// topicSlugs maps the classifier's topic slugs to ids (fixed in migration 00001).
// Only active topics: "tv" (7) was retired by migration 00016, so a model that still
// answers "tv" has that topic dropped like any other unknown slug.
var topicSlugs = map[string]int16{
	"business": 1, "tech": 2, "science": 3, "daily": 4, "travel": 5,
	"food": 6, "movies": 8, "history": 9, "fun": 10,
}

// Tags is the controlled list of fine-grained tags (used for recommendation, not shown as tabs).
var Tags = []string{
	"startup", "marketing", "investing", "personal-finance", "economics", "career", "productivity", "leadership",
	"ai", "gadgets", "smartphones", "computers", "software", "gaming-tech", "cars", "electric-vehicles", "space",
	"physics", "biology", "medicine", "health", "fitness", "psychology", "math", "environment", "climate",
	"engineering", "architecture", "vlog", "lifestyle", "family", "relationships", "education", "language-learning",
	"city-life", "travel-guide", "street-food", "cooking", "baking", "restaurants", "culture", "art", "music",
	"film", "tv-series", "comedy", "interview", "documentary", "ancient-history", "modern-history", "war",
	"politics", "sports", "nature", "animals", "fashion", "design", "books", "news",
}

// CEFR returns the CEFR label for a level on the 1..10 scale (plan table).
func CEFR(level float64) string {
	labels := []string{"A1", "A1+", "A2", "A2+", "B1", "B1+", "B2", "B2+", "C1", "C2"}
	i := int(math.Round(level)) - 1
	return labels[max(0, min(9, i))]
}

const classifySystem = `You label English videos for a language-learning app.
Return JSON: {"topics":[{"slug":"...","weight":0.7}],"tags":[{"slug":"...","weight":0.5}],"level":6.5,"why":"..."}
- topics: 1 to 3 from this fixed list, weights summing to 1, drop any topic under 0.2:
  business (Business & Startup), tech (Tech & AI), science (Science & Explained), daily (Daily Life & Vlog),
  travel (Travel), food (Food & Cooking), movies (Movie Reviews), history (History), fun (Entertainment)
- tags: up to 5 from this list only: {{TAGS}}
- level: listening difficulty for an English learner on this scale (decimals allowed):
  1 A1 a few words / 2 A1+ greetings / 3 A2 simple slow talk / 4 A2+ beginner lessons /
  5 B1 everyday videos with subtitles / 6 B1+ vlogs and interviews / 7 B2 most tech and business videos /
  8 B2+ most videos without translation / 9 C1 fast speech, accents, jargon / 10 C2 near-native.
  Judge vocabulary, grammar, idioms, topic density and the speaking rate given.
- why: one short sentence.`

type weightedSlug struct {
	Slug   string  `json:"slug"`
	Weight float64 `json:"weight"`
}

type classifyOut struct {
	Topics []weightedSlug `json:"topics"`
	Tags   []weightedSlug `json:"tags"`
	Level  float64        `json:"level"`
	Why    string         `json:"why"`
}

// topicWeights keeps the classifier's known topics weighing at least 0.2 and
// renormalises them to sum to 1. With none left it falls back to the channel's default
// topic (when that is still active); otherwise the result is empty and the video keeps
// the topics it had.
func topicWeights(topics []weightedSlug, defaultTopic *int16) map[int16]float32 {
	out := map[int16]float32{}
	var sum float64
	for _, t := range topics {
		if id, ok := topicSlugs[t.Slug]; ok && t.Weight >= 0.2 {
			out[id] += float32(t.Weight)
			sum += t.Weight
		}
	}
	if len(out) == 0 && defaultTopic != nil && store.ActiveTopic(*defaultTopic) {
		out[*defaultTopic] = 1
		sum = 1
	}
	for id, w := range out { // renormalise to 1
		out[id] = float32(float64(w) / sum)
	}
	return out
}

var (
	weightedSchema = map[string]any{
		"type": "ARRAY",
		"items": map[string]any{
			"type":       "OBJECT",
			"properties": map[string]any{"slug": map[string]any{"type": "STRING"}, "weight": map[string]any{"type": "NUMBER"}},
			"required":   []string{"slug", "weight"},
		},
	}
	classifySchema = map[string]any{
		"type": "OBJECT",
		"properties": map[string]any{
			"topics": weightedSchema,
			"tags":   weightedSchema,
			"level":  map[string]any{"type": "NUMBER"},
			"why":    map[string]any{"type": "STRING"},
		},
		"required": []string{"topics", "tags", "level", "why"},
	}
)

// Analyze computes topics, tags, difficulty and the content embedding for a video.
func (p *Pipeline) Analyze(ctx context.Context, v store.VideoForPipeline, cues []segment.Cue) (store.VideoAnalysis, llm.Usage, error) {
	var usage llm.Usage
	st := segment.Measure(cues)
	sample := transcriptSample(cues, 9000)
	desc := v.Description
	if len(desc) > 600 {
		desc = desc[:600]
	}
	prompt := fmt.Sprintf("Title: %s\nChannel: %s\nDescription: %s\nSpeaking rate: %.0f words per minute\n\nTranscript:\n%s",
		v.Title, v.ChannelTitle, desc, st.WordsPerMinute, sample)
	resp, err := p.LLM.Generate(ctx, llm.Request{
		Model: p.Cfg.ClassifyModel, System: strings.ReplaceAll(classifySystem, "{{TAGS}}", strings.Join(Tags, ", ")),
		Prompt: prompt, JSON: true, Schema: classifySchema, MaxTokens: 2048,
	})
	if err != nil {
		return store.VideoAnalysis{}, usage, fmt.Errorf("classify: %w", err)
	}
	usage.Add(resp.Usage)
	var out classifyOut
	if err := llm.DecodeJSON(resp.Text, &out); err != nil {
		return store.VideoAnalysis{}, usage, fmt.Errorf("decode classify: %w", err)
	}

	a := store.VideoAnalysis{Topics: topicWeights(out.Topics, v.DefaultTopicID), Tags: map[string]float32{}, WPM: float32(st.WordsPerMinute)}
	allowed := map[string]bool{}
	for _, t := range Tags {
		allowed[t] = true
	}
	for _, t := range out.Tags {
		if allowed[t.Slug] && len(a.Tags) < 5 {
			a.Tags[t.Slug] = float32(math.Max(0.1, math.Min(1, t.Weight)))
		}
	}

	level := out.Level
	if level < 1 || level > 10 {
		level = 5
	}
	// Speaking rate nudges the estimate: ~150 wpm is a typical conversational pace.
	level += math.Max(-0.7, math.Min(0.7, (st.WordsPerMinute-150)/60))
	level = math.Round(math.Max(1, math.Min(10, level))*10) / 10
	a.Level = float32(level)
	a.CEFR = CEFR(level)
	a.Features = map[string]any{
		"wpm": st.WordsPerMinute, "llm_level": out.Level, "why": out.Why, "cues": len(cues),
		"classify_model": resp.Model,
	}

	// Content embedding: title + description + transcript head (plan: "Vector nội dung").
	embText := v.Title + "\n" + desc + "\n" + transcriptSample(cues, 6000)
	vecs, err := p.LLM.Embed(ctx, p.Cfg.EmbedModel, []string{embText}, 768)
	if err != nil {
		return a, usage, fmt.Errorf("embed: %w", err)
	}
	a.Embedding = vecs[0]
	return a, usage, nil
}

func transcriptSample(cues []segment.Cue, maxChars int) string {
	var sb strings.Builder
	for _, c := range cues {
		if sb.Len()+len(c.Text)+1 > maxChars {
			break
		}
		sb.WriteString(c.Text)
		sb.WriteByte(' ')
	}
	return strings.TrimSpace(sb.String())
}

func itoa(n int) string     { return strconv.Itoa(n) }
func ftoa(f float64) string { return strconv.FormatFloat(f, 'f', 3, 64) }
