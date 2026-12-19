import { isDue, type SavedWord } from '@/lib/store/learner';
import type { Dict, DictEntry } from '@/lib/words/dict';
import { memoryLevel } from '@/lib/words/fsrs';
import { normalizeWord } from '@/lib/words/tokenize';

/** The Words list's groups; they split the list: every word is in exactly one besides All. */
export type WordFilter = 'all' | 'due' | 'learning' | 'mastered';
export type WordSort = 'recent' | 'az' | 'memory';

/** Mastered: remembered for two weeks or more (four or five memory bars). */
export const isMastered = (w: SavedWord) => memoryLevel(w.card) >= 4;

export function groupOf(w: SavedWord, now: number): Exclude<WordFilter, 'all'> {
  if (isDue(w, now)) return 'due';
  return isMastered(w) ? 'mastered' : 'learning';
}

export function counts(words: readonly SavedWord[], now: number): Record<WordFilter, number> {
  const c = { all: words.length, due: 0, learning: 0, mastered: 0 };
  for (const w of words) c[groupOf(w, now)]++;
  return c;
}

/** The list for a group, search and sort. Search matches the word, the form saved and the meaning. */
export function listWords(words: readonly SavedWord[], o: { filter: WordFilter; query: string; sort: WordSort; now: number; dict: Dict | null }): SavedWord[] {
  const q = o.query.trim().toLowerCase();
  const list = words.filter(
    (w) =>
      (o.filter === 'all' || groupOf(w, o.now) === o.filter) &&
      (!q || w.lemma.includes(q) || w.word.toLowerCase().includes(q) || (o.dict?.entries[w.lemma]?.meaning.toLowerCase().includes(q) ?? false)),
  );
  if (o.sort === 'az') return list.sort((a, b) => a.lemma.localeCompare(b.lemma));
  if (o.sort === 'memory') return list.sort((a, b) => memoryLevel(a.card) - memoryLevel(b.card) || (a.card?.due ?? 0) - (b.card?.due ?? 0));
  return list.sort((a, b) => b.savedAt - a.savedAt);
}

/** "New" for a word never reviewed, "Due" for one whose review time has come. */
export function tagOf(w: SavedWord, now: number): 'new' | 'due' | null {
  if (!w.card) return 'new';
  return isDue(w, now) ? 'due' : null;
}

/** Words for "Add a word": the typed word first, then entries starting with it. */
export function suggest(dict: Dict, typed: string, limit = 8): DictEntry[] {
  const q = normalizeWord(typed);
  if (!q) return [];
  const exact = dict.entries[dict.forms[q] ?? q];
  const rest = Object.values(dict.entries)
    .filter((e) => e.lemma.startsWith(q) && e !== exact)
    .sort((a, b) => a.lemma.length - b.lemma.length || a.lemma.localeCompare(b.lemma));
  return [...(exact ? [exact] : []), ...rest].slice(0, limit);
}

/** Minutes a review of `n` cards takes, about 20 seconds each. */
export const reviewMinutes = (n: number) => Math.max(1, Math.round(n / 3));
