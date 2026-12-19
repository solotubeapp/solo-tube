import type { SavedWord } from '@/lib/store/learner';
import { DICT } from '@/test/fixtures';
import { toDict } from '@/lib/words/dict';
import { freshCard } from '@/lib/words/fsrs';
import { answer, nextDue, skipMissing, startReview } from './review-logic';
import { counts, groupOf, isMastered, listWords, reviewMinutes, suggest, tagOf } from './words-logic';

const NOW = 1_000_000_000_000;
const DAY = 86_400_000;
const card = (due: number, stability: number) => ({ ...freshCard(0), state: 2 as const, step: null, stability, difficulty: 5, due, lastReview: NOW - DAY });
const w = (lemma: string, o: Partial<SavedWord> = {}): SavedWord => ({ lemma, word: lemma, videoId: 'v', t: 0, en: '', vi: '', savedAt: 0, ...o });

const WORDS = [
  w('tiny', { savedAt: 3 }),
  w('resource', { savedAt: 1, word: 'Resources', card: card(NOW - DAY, 2) }),
  w('drive', { savedAt: 2, card: card(NOW + DAY, 3) }),
  w('natural', { savedAt: 4, card: card(NOW + 9 * DAY, 30) }),
];

describe('words list', () => {
  it('splits words into due, learning and mastered', () => {
    expect(WORDS.map((x) => groupOf(x, NOW))).toEqual(['due', 'due', 'learning', 'mastered']);
    expect(counts(WORDS, NOW)).toEqual({ all: 4, due: 2, learning: 1, mastered: 1 });
    expect(isMastered(WORDS[3]!)).toBe(true);
    expect(WORDS.map((x) => tagOf(x, NOW))).toEqual(['new', 'due', null, null]);
  });

  it('filters, searches and sorts', () => {
    const o = { filter: 'all' as const, query: '', sort: 'recent' as const, now: NOW, dict: DICT };
    expect(listWords(WORDS, o).map((x) => x.lemma)).toEqual(['natural', 'tiny', 'drive', 'resource']);
    expect(listWords(WORDS, { ...o, sort: 'az' }).map((x) => x.lemma)).toEqual(['drive', 'natural', 'resource', 'tiny']);
    expect(listWords(WORDS, { ...o, sort: 'memory' }).map((x) => x.lemma)).toEqual(['tiny', 'resource', 'drive', 'natural']);
    expect(listWords(WORDS, { ...o, filter: 'due' }).map((x) => x.lemma)).toEqual(['tiny', 'resource']);
    // The word, the saved form and the meaning are searched.
    expect(listWords(WORDS, { ...o, query: ' RES' }).map((x) => x.lemma)).toEqual(['resource']);
    expect(listWords(WORDS, { ...o, query: 'nghĩa tiny' }).map((x) => x.lemma)).toEqual(['tiny']);
    expect(listWords(WORDS, { ...o, query: 'nghĩa tiny', dict: null })).toEqual([]);
    expect(listWords([w('zz')], { ...o, query: 'nghĩa' })).toEqual([]);
    // Weakest first: equal bars go by review time, never-reviewed words first.
    const tie = [w('b', { card: card(NOW + 2 * DAY, 2) }), w('a', { card: card(NOW + DAY, 2) }), w('c'), w('d')];
    expect(listWords(tie, { ...o, sort: 'memory' }).map((x) => x.lemma)).toEqual(['c', 'd', 'a', 'b']);
  });

  it('suggests dictionary words for "Add a word"', () => {
    expect(suggest(DICT, '')).toEqual([]);
    expect(suggest(DICT, 'Resources').map((e) => e.lemma)).toEqual(['resource']);
    expect(suggest(DICT, 'n').map((e) => e.lemma)).toEqual(['natural']);
    const d = toDict({ entries: { at: { lemma: 'at' }, ate: { lemma: 'ate' }, atom: { lemma: 'atom' }, atlas: { lemma: 'atlas' }, atop: { lemma: 'atop' } } });
    expect(suggest(d, 'at').map((e) => e.lemma)).toEqual(['at', 'ate', 'atom', 'atop', 'atlas']);
    expect(suggest(d, 'at', 2)).toHaveLength(2);
    expect(reviewMinutes(0)).toBe(1);
    expect(reviewMinutes(12)).toBe(4);
  });
});

describe('review session', () => {
  it('queues overdue words first, then new words in saved order', () => {
    const s = startReview([...WORDS, w('country', { savedAt: 1 }), w('old', { card: card(NOW - 5 * DAY, 2) })], NOW);
    expect(s.queue).toEqual(['old', 'resource', 'country', 'tiny']);
    expect(startReview(WORDS, NOW, 1).queue).toEqual(['resource']);
  });

  it('takes out what you got, puts misses at the back', () => {
    let s = startReview(WORDS, NOW);
    s = answer(s, false);
    expect(s).toMatchObject({ queue: ['tiny', 'resource'], again: 1, gotIt: 0 });
    s = answer(answer(s, true), true);
    expect(s).toMatchObject({ queue: [], gotIt: 2, total: 2 });
    expect(answer(s, true)).toBe(s);
    expect(skipMissing(startReview(WORDS, NOW), new Set(['tiny'])).queue).toEqual(['tiny']);
  });

  it('finds the next due time', () => {
    expect(nextDue(WORDS)).toBe(NOW - DAY);
    expect(nextDue([w('a')])).toBeNull();
  });
});
