package store

import (
	"context"
	"time"

	"github.com/jackc/pgx/v5"
)

// DictEntry is a dictionary entry shown on the tap-to-translate sheet.
type DictEntry struct {
	Lemma      string    `json:"lemma"`
	Lang       string    `json:"lang"`
	IPAUS      string    `json:"ipa_us"`
	IPAUK      string    `json:"ipa_uk"`
	POS        string    `json:"pos"`
	Meaning    string    `json:"meaning"`
	Definition string    `json:"definition"`
	Tip        string    `json:"tip"`
	AudioUS    string    `json:"audio_us"`
	AudioUK    string    `json:"audio_uk"`
	Source     string    `json:"source"`
	Quality    int16     `json:"-"`
	UpdatedAt  time.Time `json:"-"`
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
	return e, notFound(err)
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
