package explain

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"golang.org/x/sync/errgroup"
	"golang.org/x/sync/singleflight"

	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/segment"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// Service connects the Explainer to the catalog and the shared answer cache.
type Service struct {
	Store     *store.Store
	Explainer *Explainer

	group singleflight.Group
}

// ErrNoLine means the video has no published subtitles or no such line.
var ErrNoLine = errors.New("explain: line not found")

// LoadVideo loads a ready video's published English track with its translation into
// lang as an Input (Index unset).
func (s *Service) LoadVideo(ctx context.Context, videoID, lang string) (Input, error) {
	v, err := s.Store.GetVideoForPipeline(ctx, videoID)
	if errors.Is(err, store.ErrNotFound) {
		return Input{}, ErrNoLine
	}
	if err != nil {
		return Input{}, err
	}
	en, err := s.Store.GetTrack(ctx, videoID, "en")
	if errors.Is(err, store.ErrNotFound) || (err == nil && en.Status != "published") {
		return Input{}, ErrNoLine
	}
	if err != nil {
		return Input{}, err
	}
	var cues []segment.Cue
	if err := json.Unmarshal(en.Cues, &cues); err != nil {
		return Input{}, fmt.Errorf("en track of %s: %w", videoID, err)
	}
	tr := map[int]string{}
	if t, err := s.Store.GetTrack(ctx, videoID, lang); err == nil && t.Status == "published" {
		var lines []struct {
			ID   int    `json:"i"`
			Text string `json:"t"`
		}
		if err := json.Unmarshal(t.Cues, &lines); err != nil {
			return Input{}, fmt.Errorf("%s track of %s: %w", lang, videoID, err)
		}
		for _, l := range lines {
			tr[l.ID] = l.Text
		}
	} else if err != nil && !errors.Is(err, store.ErrNotFound) {
		return Input{}, err
	}
	in := Input{VideoID: videoID, Title: v.Title, Channel: v.ChannelTitle, Lang: lang, Index: -1, Lines: make([]Line, len(cues))}
	for i, c := range cues {
		in.Lines[i] = Line{ID: c.ID, Start: c.Start, End: c.End, EN: c.Text, TR: tr[c.ID]}
	}
	return in, nil
}

// Locate sets in.Index to the line with cue id cueID, or (cueID < 0) to the line
// starting at at seconds (the app knows the start of the line it shows).
func Locate(in Input, cueID int, at float64) (Input, error) {
	best, bestD := -1, math.MaxFloat64
	for i, l := range in.Lines {
		if cueID >= 0 {
			if l.ID == cueID {
				in.Index = i
				return in, nil
			}
			continue
		}
		if d := math.Abs(l.Start - at); d < bestD {
			best, bestD = i, d
		}
	}
	if cueID < 0 && best >= 0 && bestD <= 0.6 {
		in.Index = best
		return in, nil
	}
	return in, ErrNoLine
}

// NormalizeFocus lower-cases a tapped word and drops surrounding punctuation;
// anything that is not a plain word becomes "".
func NormalizeFocus(w string) string {
	w = strings.ToLower(strings.TrimSpace(strings.ReplaceAll(w, "’", "'")))
	w = strings.Trim(w, ".,!?;:\"()[]{}…-")
	if w == "" || len(w) > 40 {
		return ""
	}
	for _, r := range w {
		if !(r == '\'' || r == '-' || (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9')) {
			return ""
		}
	}
	return w
}

// InSentence reports whether focus (a NormalizeFocus result) is one of the words of
// sentence. Answers about a word are only made for words of the line explained.
func InSentence(focus, sentence string) bool {
	if focus == "" {
		return false
	}
	for _, w := range strings.Fields(sentence) {
		if NormalizeFocus(w) == focus {
			return true
		}
	}
	return false
}

// First returns the shared first explanation of in.Line() (focus in.Focus): the
// cached one when there is one for the current English line, otherwise a new one,
// generated once even when many learners ask at the same moment.
func (s *Service) First(ctx context.Context, in Input) (Answer, error) {
	line := in.Line()
	key := store.ExplainKey{VideoID: in.VideoID, CueID: line.ID, Focus: in.Focus, Lang: in.Lang, PromptVersion: PromptVersion}
	if a, ok, err := s.cached(ctx, key, line.EN); err != nil || ok {
		return a, err
	}
	if in.Focus != "" {
		// The sentence answer (usually pre-generated) may already explain the word.
		plain := key
		plain.Focus = ""
		if a, ok, err := s.cached(ctx, plain, line.EN); err != nil {
			return Answer{}, err
		} else if ok && a.CoversFocus(in.Focus) {
			return a, nil
		}
	}
	sfKey := fmt.Sprintf("%s|%d|%s|%s|%s", key.VideoID, key.CueID, key.Focus, key.Lang, key.PromptVersion)
	v, err, _ := s.group.Do(sfKey, func() (any, error) {
		// Not tied to the first caller's request: others may be waiting on it.
		gctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 60*time.Second)
		defer cancel()
		a, meta, err := s.Explainer.Explain(gctx, in)
		if err != nil {
			return Answer{}, err
		}
		row, err := s.put(gctx, key, line.EN, a, meta)
		if err != nil {
			return Answer{}, err
		}
		var stored Answer
		if err := json.Unmarshal(row.Answer, &stored); err != nil {
			return Answer{}, err
		}
		return stored, nil
	})
	if err != nil {
		return Answer{}, err
	}
	return v.(Answer), nil
}

func (s *Service) cached(ctx context.Context, key store.ExplainKey, sentence string) (Answer, bool, error) {
	row, err := s.Store.GetExplainCache(ctx, key)
	if errors.Is(err, store.ErrNotFound) {
		return Answer{}, false, nil
	}
	if err != nil {
		return Answer{}, false, err
	}
	if row.Sentence != sentence {
		return Answer{}, false, nil // made for an older version of the line
	}
	var a Answer
	if err := json.Unmarshal(row.Answer, &a); err != nil {
		// Unreadable: drop it so the regenerated answer can take its place (put never
		// replaces a row made for the same sentence).
		return Answer{}, false, s.Store.DeleteExplainCache(ctx, key)
	}
	return a, true, nil
}

func (s *Service) put(ctx context.Context, key store.ExplainKey, sentence string, a Answer, meta Meta) (store.ExplainCached, error) {
	ab, _ := json.Marshal(a) // strings and slices of them: cannot fail
	ub, _ := json.Marshal(meta.Usage)
	return s.Store.PutExplainCache(ctx, store.ExplainCached{ExplainKey: key, Sentence: sentence, Answer: ab, Model: meta.Model, Usage: ub})
}

// ---------------------------------------------------------------- pre-generation

// BatchOptions configures pre-generation.
type BatchOptions struct {
	Lang        string
	BatchSize   int  // lines per LLM call, default 6
	Concurrency int  // parallel LLM calls, default 4
	Force       bool // regenerate lines that already have an answer
	Logf        func(format string, args ...any)
}

func (o BatchOptions) withDefaults() BatchOptions {
	if o.BatchSize <= 0 {
		o.BatchSize = 6
	}
	if o.Concurrency <= 0 {
		o.Concurrency = 4
	}
	if o.Logf == nil {
		o.Logf = func(string, ...any) {}
	}
	return o
}

// BatchStats summarises a pre-generation run.
type BatchStats struct {
	Lines     int       `json:"lines"`     // explainable lines seen
	Cached    int       `json:"cached"`    // already had a current answer (skipped)
	Generated int       `json:"generated"` // new answers stored
	Failed    int       `json:"failed"`
	Usage     llm.Usage `json:"usage"`
}

// Add accumulates stats.
func (b *BatchStats) Add(o BatchStats) {
	b.Lines += o.Lines
	b.Cached += o.Cached
	b.Generated += o.Generated
	b.Failed += o.Failed
	b.Usage.Add(o.Usage)
}

// Pending returns the positions in in.Lines that are explainable and not in done
// (cue id -> English line it was made for), grouped into chunks of size consecutive
// lines. It is shared by the database batch and the static generator, so both resume
// the same way.
func Pending(in Input, done map[int]string, size int, force bool) (chunks [][]int, lines, cached int) {
	var cur []int
	for i, l := range in.Lines {
		if !Explainable(l.EN) {
			continue
		}
		lines++
		if prev, ok := done[l.ID]; ok && prev == l.EN && !force {
			cached++
			continue
		}
		cur = append(cur, i)
		if len(cur) == size {
			chunks = append(chunks, cur)
			cur = nil
		}
	}
	if len(cur) > 0 {
		chunks = append(chunks, cur)
	}
	return chunks, lines, cached
}

// RunChunks explains every chunk with at most concurrency calls in flight and hands
// each answer to save as soon as its chunk is done (so an interrupted run keeps what
// it paid for), logging a progress line per finished call. It stops early when ctx
// ends, or as soon as the model's quota is exhausted (llm.ErrQuotaExhausted, e.g.
// Gemini's per-day limit): calls still in flight are cancelled and the error is
// returned, so a batch job fails fast instead of retrying for hours.
func (e *Explainer) RunChunks(ctx context.Context, in Input, chunks [][]int, concurrency int, save func(Line, Answer, Meta) error, logf func(string, ...any)) (BatchStats, error) {
	var st BatchStats
	var mu sync.Mutex
	var finished atomic.Int32
	g, gctx := errgroup.WithContext(ctx)
	g.SetLimit(max(1, concurrency))
	for _, chunk := range chunks {
		if gctx.Err() != nil {
			break
		}
		g.Go(func() error {
			began := time.Now()
			answers, meta, err := e.ExplainMany(gctx, in, chunk)
			if ctx.Err() != nil {
				return ctx.Err()
			}
			var local BatchStats
			local.Usage = meta.Usage
			// Each stored answer carries its share of the chunk's tokens.
			share := meta
			n := len(chunk)
			share.Usage = llm.Usage{Prompt: meta.Usage.Prompt / n, Output: meta.Usage.Output / n, Thoughts: meta.Usage.Thoughts / n, CachedRead: meta.Usage.CachedRead / n}
			// Answers got before the run was stopped were paid for: keep them.
			for _, x := range chunk {
				l := in.Lines[x]
				a, ok := answers[l.ID]
				if !ok {
					local.Failed++
					continue
				}
				if err := save(l, a, share); err != nil {
					logf("save line %d: %v", l.ID, err)
					local.Failed++
					continue
				}
				local.Generated++
			}
			first, last := in.Lines[chunk[0]].ID, in.Lines[chunk[len(chunk)-1]].ID
			mu.Lock()
			st.Add(local)
			mu.Unlock()
			if errors.Is(err, llm.ErrQuotaExhausted) {
				logf("%s: lines %d-%d: %v", in.VideoID, first, last, err)
				return err // cancels the calls in flight
			}
			if gctx.Err() != nil {
				return gctx.Err()
			}
			if err != nil {
				logf("%s: lines %d-%d: %v", in.VideoID, first, last, err)
			}
			logf("%s: call %d/%d done (lines %d-%d): %d answers, %d failed, %d+%d tokens, %s",
				in.VideoID, finished.Add(1), len(chunks), first, last, local.Generated, local.Failed,
				meta.Usage.Prompt, meta.Usage.Output, time.Since(began).Round(100*time.Millisecond))
			return nil
		})
	}
	err := g.Wait()
	if err == nil {
		err = ctx.Err()
	}
	return st, err
}

// BatchVideo fills the shared cache with the sentence answer of every explainable
// line of a video. Lines that already have an answer for the current prompt version
// and English text are skipped, so a run can be interrupted and started again.
func (s *Service) BatchVideo(ctx context.Context, videoID string, o BatchOptions) (BatchStats, error) {
	o = o.withDefaults()
	in, err := s.LoadVideo(ctx, videoID, o.Lang)
	if err != nil {
		return BatchStats{}, err
	}
	done, err := s.Store.ExplainCachedSentences(ctx, videoID, o.Lang, PromptVersion)
	if err != nil {
		return BatchStats{}, err
	}
	chunks, lines, cached := Pending(in, done, o.BatchSize, o.Force)
	o.Logf("%s: %d explainable lines, %d cached, %d calls to make", videoID, lines, cached, len(chunks))
	st, err := s.Explainer.RunChunks(ctx, in, chunks, o.Concurrency, func(l Line, a Answer, meta Meta) error {
		key := store.ExplainKey{VideoID: videoID, CueID: l.ID, Lang: o.Lang, PromptVersion: PromptVersion}
		if o.Force {
			// Force replaces the row even when the line did not change.
			if err := s.Store.DeleteExplainCache(ctx, key); err != nil {
				return err
			}
		}
		_, err := s.put(ctx, key, l.EN, a, meta)
		return err
	}, o.Logf)
	st.Lines, st.Cached = lines, cached
	return st, err
}
