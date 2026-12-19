package explain

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// The static web preview has no backend: it reads pre-generated sentence answers
// from data/explain/<videoId>.<lang>.json.

// StaticItem is one line's answer in a static file.
type StaticItem struct {
	ID     int     `json:"i"`
	Start  float64 `json:"s"`
	EN     string  `json:"en"`
	Answer Answer  `json:"answer"`
}

// StaticFile is data/explain/<videoId>.<lang>.json.
type StaticFile struct {
	VideoID       string       `json:"video_id"`
	Lang          string       `json:"lang"`
	PromptVersion string       `json:"prompt_version"`
	Items         []StaticItem `json:"items"`
}

// StaticPath is the file name of a video's static answers under dir.
func StaticPath(dir, videoID, lang string) string {
	return filepath.Join(dir, videoID+"."+lang+".json")
}

// ReadStatic loads a static file; a missing file is an empty one.
func ReadStatic(path string) (StaticFile, error) {
	var f StaticFile
	b, err := os.ReadFile(path)
	if errors.Is(err, fs.ErrNotExist) {
		return f, nil
	}
	if err != nil {
		return f, err
	}
	return f, json.Unmarshal(b, &f)
}

// WriteStatic writes f atomically (temp file + rename), items sorted by line id.
func WriteStatic(path string, f StaticFile) error {
	sort.Slice(f.Items, func(i, j int) bool { return f.Items[i].ID < f.Items[j].ID })
	if f.Items == nil {
		f.Items = []StaticItem{}
	}
	b, err := json.Marshal(f)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, b, 0o644); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

// SubsFile is a static snapshot subtitle file (data/subs/<id>.<lang>.json).
type SubsFile struct {
	VideoID string `json:"video_id"`
	Lang    string `json:"lang"`
	Cues    []Line `json:"cues"`
}

// LoadSubsInput reads a snapshot subtitle file as an Input. titles maps video id to
// title and channel (from catalog.json), when known.
func LoadSubsInput(path string, titles map[string][2]string) (Input, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return Input{}, err
	}
	var sf SubsFile
	if err := json.Unmarshal(b, &sf); err != nil {
		return Input{}, fmt.Errorf("%s: %w", path, err)
	}
	if sf.VideoID == "" || sf.Lang == "" {
		return Input{}, fmt.Errorf("%s: missing video_id or lang", path)
	}
	t := titles[sf.VideoID]
	return Input{VideoID: sf.VideoID, Title: t[0], Channel: t[1], Lines: sf.Cues, Lang: sf.Lang, Index: -1}, nil
}

// CatalogTitles reads title and channel title per video from a snapshot catalog.json.
func CatalogTitles(path string) (map[string][2]string, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var c struct {
		Videos []struct {
			ID      string `json:"id"`
			Title   string `json:"title"`
			Channel struct {
				Title string `json:"title"`
			} `json:"channel"`
		} `json:"videos"`
	}
	if err := json.Unmarshal(b, &c); err != nil {
		return nil, err
	}
	out := make(map[string][2]string, len(c.Videos))
	for _, v := range c.Videos {
		out[v.ID] = [2]string{v.Title, v.Channel.Title}
	}
	return out, nil
}

// GenerateStatic fills the static file at path with answers for every explainable
// line of in, keeping the answers already there (resumable: the file is rewritten
// after every finished chunk, so an interrupted run loses at most the calls in flight).
func (e *Explainer) GenerateStatic(ctx context.Context, in Input, path string, o BatchOptions) (BatchStats, error) {
	o = o.withDefaults()
	f, err := ReadStatic(path)
	if err != nil {
		return BatchStats{}, err
	}
	if f.PromptVersion != PromptVersion || f.Lang != in.Lang || f.VideoID != in.VideoID {
		f = StaticFile{} // other prompt or video: start over
	}
	f.VideoID, f.Lang, f.PromptVersion = in.VideoID, in.Lang, PromptVersion
	byID := map[int]StaticItem{}
	done := map[int]string{}
	for _, it := range f.Items {
		byID[it.ID] = it
		done[it.ID] = it.EN
	}
	chunks, lines, cached := Pending(in, done, o.BatchSize, o.Force)
	o.Logf("%s: %d explainable lines, %d done, %d calls to make", in.VideoID, lines, cached, len(chunks))
	var mu sync.Mutex
	flush := func() error {
		out := f
		out.Items = make([]StaticItem, 0, len(byID))
		for _, it := range byID {
			out.Items = append(out.Items, it)
		}
		return WriteStatic(path, out)
	}
	pending := 0
	st, err := e.RunChunks(ctx, in, chunks, o.Concurrency, func(l Line, a Answer, _ Meta) error {
		mu.Lock()
		defer mu.Unlock()
		byID[l.ID] = StaticItem{ID: l.ID, Start: l.Start, EN: l.EN, Answer: a}
		pending++
		if pending >= o.BatchSize {
			pending = 0
			return flush()
		}
		return nil
	}, o.Logf)
	st.Lines, st.Cached = lines, cached
	// Drop answers for lines that no longer exist in the subtitles.
	live := map[int]string{}
	for _, l := range in.Lines {
		live[l.ID] = l.EN
	}
	mu.Lock()
	for id, it := range byID {
		if en, ok := live[id]; !ok || en != it.EN {
			delete(byID, id)
		}
	}
	ferr := flush()
	mu.Unlock()
	return st, errors.Join(err, ferr)
}

// StaticFromCache builds a static file from the shared cache rows of a video,
// keeping only answers made for the current English lines.
func StaticFromCache(videoID, lang string, lines []Line, rows []store.ExplainCached) (StaticFile, error) {
	f := StaticFile{VideoID: videoID, Lang: lang, PromptVersion: PromptVersion, Items: []StaticItem{}}
	byID := make(map[int]store.ExplainCached, len(rows))
	for _, r := range rows {
		byID[r.CueID] = r
	}
	for _, l := range lines {
		r, ok := byID[l.ID]
		if !ok || r.Sentence != l.EN {
			continue
		}
		var a Answer
		if err := json.Unmarshal(r.Answer, &a); err != nil {
			return f, fmt.Errorf("answer for %s line %d: %w", videoID, l.ID, err)
		}
		f.Items = append(f.Items, StaticItem{ID: l.ID, Start: l.Start, EN: l.EN, Answer: a})
	}
	return f, nil
}

// SubsFiles lists the snapshot subtitle files of lang in dir.
func SubsFiles(dir, lang string) ([]string, error) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil, err
	}
	var out []string
	for _, e := range entries {
		if !e.IsDir() && strings.HasSuffix(e.Name(), "."+lang+".json") {
			out = append(out, filepath.Join(dir, e.Name()))
		}
	}
	sort.Strings(out)
	return out, nil
}
