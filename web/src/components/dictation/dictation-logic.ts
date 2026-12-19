import type { DictationResult } from '@/lib/dictation/checker';
import { dictationSources, type DictationItem } from '@/lib/dictation/items';
import type { Library } from '@/lib/data/library';
import type { LearnerState } from '@/lib/store/learner';
import { lookup, type Dict, type DictEntry } from '@/lib/words/dict';

/** Small words never worth a "here means" card. */
const SKIP = new Set([
  'the', 'a', 'an', 'to', 'of', 'and', 'or', 'in', 'on', 'at', 'is', 'it', 'i', 'you', 'we', 'they', 'he', 'she', 'be', 'so',
  'do', 'not', 'but', 'for', 'with', 'that', 'this', 'my', 'your', 'are', 'was', 'as', 'by', 'up',
]); // prettier-ignore

/** The first meaningful word the learner missed (of the first three), with its dictionary entry. */
export function missedWord(dict: Dict | null, r: DictationResult): { word: string; entry: DictEntry } | null {
  if (!dict) return null;
  const words = [...new Set(r.missedWords.map((w) => w.toLowerCase()))].filter((w) => w.length > 2 && !SKIP.has(w) && !/[\d'’]/.test(w)); // contractions look up the wrong word
  for (const word of words.slice(0, 3)) {
    const entry = lookup(dict, word);
    // Names teach nothing ("singapore" means Singapore, "Bayes (tên riêng)").
    if (entry?.meaning && !isName(word, entry.meaning)) return { word, entry };
  }
  return null;
}

const isName = (word: string, meaning: string) => /tên riêng/i.test(meaning) || shortMeaning(meaning).toLowerCase() === word;

/** The meaning's first sense ("gốc; nguồn" -> "gốc"). */
export const shortMeaning = (m: string) => m.split(/[;,]/)[0]!.trim();

/** The Free counter shows only when 20% or less is left ("1 free sentence left today"). */
export const showCounter = (left: number, limit: number) => limit > 0 && left * 5 <= limit;

/** A score of 80% or more is "good" (green feedback). */
export const isGood = (r: DictationResult) => r.score >= 0.8;

/** The video ids to take sentences from, for this learner. */
export function sourcesFor(s: Pick<LearnerState, 'words' | 'progress'>, library: Pick<Library, 'videos'>): string[] {
  const watched = Object.entries(s.progress)
    .sort((a, b) => b[1].at - a[1].at)
    .map(([id]) => id);
  const known = new Set(library.videos.map((v) => v.id));
  return dictationSources({
    savedVideos: s.words.map((w) => w.videoId),
    watched,
    library: library.videos.map((v) => v.id),
  }).filter((id) => known.has(id));
}

/** The saved words' videos and moments, for sentenceAt. */
export const savedMoments = (s: Pick<LearnerState, 'words'>, videoId: string) => s.words.filter((w) => w.videoId === videoId).map((w) => w.t);

export type ItemsState = { status: 'loading' } | { status: 'failed' } | { status: 'ready'; items: DictationItem[] };
