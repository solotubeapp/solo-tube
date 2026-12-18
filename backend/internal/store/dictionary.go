package store

import (
	"context"
	"time"

	"github.com/jackc/pgx/v5"

	"github.com/solotubeapp/solo-tube/backend/internal/pron"
)

// DictEntry is a dictionary entry shown on the tap-to-translate sheet.
type DictEntry struct {
	Lemma      string `json:"lemma"`
	Lang       string `json:"lang"`
	IPAUS      string `json:"ipa_us"`
	IPAUK      string `json:"ipa_uk"`
	POS        string `json:"pos"`
	Meaning    string `json:"meaning"`
	Definition string `json:"definition"`
	Tip        string `json:"tip"`
	AudioUS    string `json:"audio_us"`
	AudioUK    string `json:"audio_uk"`
	// Slow (0.7x) clips, derived from AudioUS/AudioUK by convention (".../us.mp3" ->
	// ".../us-slow.mp3"); not stored. Omitted when the entry has no audio.
	AudioUSSlow string    `json:"audio_us_slow,omitempty"`
	AudioUKSlow string    `json:"audio_uk_slow,omitempty"`
	Source      string    `json:"source"`
	Quality     int16     `json:"-"`
	UpdatedAt   time.Time `json:"-"`
}

// AudioOnly is the entry without its translation (meaning, definition, tip): what a
// pronunciation lookup needs, which does not count as a translation.
func (e DictEntry) AudioOnly() DictEntry {
	e.Meaning, e.Definition, e.Tip = "", "", ""
	return e
}

// LemmaOf resolves a surface form to its lemma (empty when unknown).
func (s *Store) LemmaOf(ctx context.Context, form string) (string, error) {
	var l string
	err := s.Pool.QueryRow(ctx, `SELECT lemma FROM word_forms WHERE form = $1`, form).Scan(&l)
	if err != nil {
		if notFound(err) == ErrNotFound {
			return "", nil
		}
		return "", err
	}
	return l, nil
}

// GetDictEntry loads an entry by lemma and native language.
func (s *Store) GetDictEntry(ctx context.Context, lemma, lang string) (DictEntry, error) {
	var e DictEntry
	err := s.Pool.QueryRow(ctx, `
		SELECT lemma, lang, ipa_us, ipa_uk, pos, meaning, definition, tip, audio_us, audio_uk, source, quality, updated_at
		FROM dictionary_entries WHERE lemma = $1 AND lang = $2`, lemma, lang).Scan(
		&e.Lemma, &e.Lang, &e.IPAUS, &e.IPAUK, &e.POS, &e.Meaning, &e.Definition, &e.Tip, &e.AudioUS, &e.AudioUK,
		&e.Source, &e.Quality, &e.UpdatedAt)
	e.fillSlow()
	return e, notFound(err)
}

func (e *DictEntry) fillSlow() {
	e.AudioUSSlow, e.AudioUKSlow = pron.SlowURL(e.AudioUS), pron.SlowURL(e.AudioUK)
}

// PronUpdate is one lemma's pronunciation data from stctl import-pronunciation. Empty
// fields leave the stored value unchanged.
type PronUpdate struct {
	Lemma, Tip, IPAUS, IPAUK, AudioUS, AudioUK string
	// Hand-written corrections of the entry's part of speech, meaning and definition.
	// An entry given a meaning becomes curated (QualityCurated), so the LLM generator
	// never writes over it again.
	POS, Meaning, Definition string
}

// QualityCurated is the quality of hand-checked dictionary data; generated entries
// (lower quality) never overwrite it.
const QualityCurated = 50

// ImportPronunciation writes tips, IPA corrections and audio URLs for existing entries
// of a language in one statement, and returns the lemmas that have no entry.
func (s *Store) ImportPronunciation(ctx context.Context, lang string, rows []PronUpdate) (updated int, missing []string, err error) {
	if len(rows) == 0 {
		return 0, nil, nil
	}
	cols := make([][]string, 9)
	for _, r := range rows {
		for i, v := range []string{r.Lemma, r.Tip, r.IPAUS, r.IPAUK, r.AudioUS, r.AudioUK, r.POS, r.Meaning, r.Definition} {
			cols[i] = append(cols[i], v)
		}
	}
	q, err := s.Pool.Query(ctx, `
		WITH u AS (
			SELECT * FROM unnest($2::text[], $3::text[], $4::text[], $5::text[], $6::text[], $7::text[], $8::text[], $9::text[], $10::text[])
				AS u(lemma, tip, ipa_us, ipa_uk, audio_us, audio_uk, pos, meaning, definition)
		), upd AS (
			UPDATE dictionary_entries d SET
				tip        = CASE WHEN u.tip <> '' THEN u.tip ELSE d.tip END,
				ipa_us     = CASE WHEN u.ipa_us <> '' THEN u.ipa_us ELSE d.ipa_us END,
				ipa_uk     = CASE WHEN u.ipa_uk <> '' THEN u.ipa_uk ELSE d.ipa_uk END,
				audio_us   = CASE WHEN u.audio_us <> '' THEN u.audio_us ELSE d.audio_us END,
				audio_uk   = CASE WHEN u.audio_uk <> '' THEN u.audio_uk ELSE d.audio_uk END,
				pos        = CASE WHEN u.pos <> '' THEN u.pos ELSE d.pos END,
				meaning    = CASE WHEN u.meaning <> '' THEN u.meaning ELSE d.meaning END,
				definition = CASE WHEN u.definition <> '' THEN u.definition ELSE d.definition END,
				quality    = CASE WHEN u.meaning <> '' THEN GREATEST(d.quality, $11::smallint) ELSE d.quality END,
				updated_at = now()
			FROM u WHERE d.lang = $1 AND d.lemma = u.lemma
			RETURNING d.lemma
		)
		SELECT u.lemma, upd.lemma IS NOT NULL FROM u LEFT JOIN upd ON upd.lemma = u.lemma`,
		lang, cols[0], cols[1], cols[2], cols[3], cols[4], cols[5], cols[6], cols[7], cols[8], QualityCurated)
	if err != nil {
		return 0, nil, err
	}
	defer q.Close()
	for q.Next() {
		var lemma string
		var ok bool
		if err := q.Scan(&lemma, &ok); err != nil {
			return 0, nil, err
		}
		if ok {
			updated++
		} else {
			missing = append(missing, lemma)
		}
	}
	return updated, missing, q.Err()
}

// SaveDictEntry stores an entry and its surface forms. A lower-quality source never
// overwrites a higher-quality one (curated > llm), but fills empty fields.
func (s *Store) SaveDictEntry(ctx context.Context, e DictEntry, forms []string) error {
	return s.Tx(ctx, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, `
			INSERT INTO dictionary_entries (lemma, lang, ipa_us, ipa_uk, pos, meaning, definition, tip, audio_us, audio_uk, source, quality)
			VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12)
			ON CONFLICT (lemma, lang) DO UPDATE SET
				ipa_us     = CASE WHEN EXCLUDED.quality >= dictionary_entries.quality AND EXCLUDED.ipa_us <> '' OR dictionary_entries.ipa_us = '' THEN EXCLUDED.ipa_us ELSE dictionary_entries.ipa_us END,
				ipa_uk     = CASE WHEN EXCLUDED.quality >= dictionary_entries.quality AND EXCLUDED.ipa_uk <> '' OR dictionary_entries.ipa_uk = '' THEN EXCLUDED.ipa_uk ELSE dictionary_entries.ipa_uk END,
				pos        = CASE WHEN EXCLUDED.quality >= dictionary_entries.quality AND EXCLUDED.pos <> '' OR dictionary_entries.pos = '' THEN EXCLUDED.pos ELSE dictionary_entries.pos END,
				meaning    = CASE WHEN EXCLUDED.quality >= dictionary_entries.quality AND EXCLUDED.meaning <> '' OR dictionary_entries.meaning = '' THEN EXCLUDED.meaning ELSE dictionary_entries.meaning END,
				definition = CASE WHEN EXCLUDED.quality >= dictionary_entries.quality AND EXCLUDED.definition <> '' OR dictionary_entries.definition = '' THEN EXCLUDED.definition ELSE dictionary_entries.definition END,
				tip        = CASE WHEN EXCLUDED.quality >= dictionary_entries.quality AND EXCLUDED.tip <> '' OR dictionary_entries.tip = '' THEN EXCLUDED.tip ELSE dictionary_entries.tip END,
				audio_us   = CASE WHEN EXCLUDED.audio_us <> '' THEN EXCLUDED.audio_us ELSE dictionary_entries.audio_us END,
				audio_uk   = CASE WHEN EXCLUDED.audio_uk <> '' THEN EXCLUDED.audio_uk ELSE dictionary_entries.audio_uk END,
				source     = CASE WHEN EXCLUDED.quality >= dictionary_entries.quality THEN EXCLUDED.source ELSE dictionary_entries.source END,
				quality    = GREATEST(EXCLUDED.quality, dictionary_entries.quality),
				updated_at = now()`,
			e.Lemma, e.Lang, e.IPAUS, e.IPAUK, e.POS, e.Meaning, e.Definition, e.Tip, e.AudioUS, e.AudioUK, e.Source, e.Quality); err != nil {
			return err
		}
		for _, f := range forms {
			if f == "" {
				continue
			}
			if _, err := tx.Exec(ctx, `INSERT INTO word_forms (form, lemma) VALUES ($1, $2) ON CONFLICT (form) DO NOTHING`, f, e.Lemma); err != nil {
				return err
			}
		}
		return nil
	})
}

// MissingLemmas returns which of the given surface forms have no entry yet in lang.
func (s *Store) MissingForms(ctx context.Context, forms []string, lang string) ([]string, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT f FROM unnest($1::text[]) AS f
		WHERE NOT EXISTS (
			SELECT 1 FROM word_forms wf JOIN dictionary_entries d ON d.lemma = wf.lemma AND d.lang = $2 WHERE wf.form = f)
		  AND NOT EXISTS (SELECT 1 FROM dictionary_entries d WHERE d.lemma = f AND d.lang = $2)`, forms, lang)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowTo[string])
}
