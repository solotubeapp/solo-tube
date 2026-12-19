import type { Cue } from '@/lib/catalog/types';
import { wordCount } from './checker';

/**
 * One dictation sentence: a stretch of subtitle lines of a video, played from the
 * video itself. Port of app/lib/features/dictation/dictation_items.dart.
 */
export interface DictationItem {
  videoId: string;
  videoTitle: string;
  /** Index of the first subtitle line of the sentence. */
  cue: number;
  start: number;
  end: number;
  en: string;
  vi: string;
  /** The learner saved a word from this sentence. */
  fromSavedWord: boolean;
}

/** Stable id, also used by the server (videoId:cue). */
export const itemKey = (i: Pick<DictationItem, 'videoId' | 'cue'>) => `${i.videoId}:${i.cue}`;

/** Sentence length limits: long enough to be worth typing, short enough to hold in memory after one listen. */
export const MIN_WORDS = 4;
export const MAX_WORDS = 16;
export const MAX_SECONDS = 9;

const SENTENCE_END = /[.?!…]["”’')\]]*$/;
const NOISE = /[[\]♪♫()#@<>{}|*_=+]|https?:/;
const startsSentence = (s: string) => /^["“'‘(]?[A-Z0-9]/.test(s.trim());

function item(videoId: string, title: string, group: readonly Cue[], en: string, lenient = false): DictationItem | null {
  const words = wordCount(en);
  const first = group[0]!;
  const last = group.at(-1)!;
  const dur = last.e - first.s;
  if (words < (lenient ? 3 : MIN_WORDS) || words > MAX_WORDS || dur > MAX_SECONDS || dur < 0.8 || NOISE.test(en)) return null;
  return {
    videoId,
    videoTitle: title,
    cue: first.i,
    start: first.s,
    end: last.e,
    en,
    vi: group
      .map((g) => g.vi.trim())
      .filter(Boolean)
      .join(' '),
    fromSavedWord: false,
  };
}

/**
 * Joins subtitle lines into whole sentences (subtitles cut long sentences into lines)
 * and keeps those of a good dictation length.
 */
export function sentencesFromCues(videoId: string, title: string, cues: readonly Cue[]): DictationItem[] {
  const out: DictationItem[] = [];
  let group: Cue[] = [];
  let prevEnded = true;
  for (const c of cues) {
    const text = c.en.trim();
    if (text === '') {
      group = [];
      prevEnded = true;
      continue;
    }
    if (group.length === 0 && !(prevEnded || startsSentence(text))) {
      prevEnded = SENTENCE_END.test(text);
      continue; // starts mid-sentence
    }
    if (group.length > 0 && c.s - group.at(-1)!.e > 1.5) {
      // A long pause: not one sentence. This line continues something we dropped.
      group = [];
      if (!startsSentence(text)) {
        prevEnded = SENTENCE_END.test(text);
        continue;
      }
    }
    group.push(c);
    const en = group.map((g) => g.en.trim()).join(' ');
    const ended = SENTENCE_END.test(text);
    prevEnded = ended;
    if (ended) {
      const it = item(videoId, title, group, en);
      if (it) out.push(it);
      group = [];
    } else if (wordCount(en) > MAX_WORDS || c.e - group[0]!.s > MAX_SECONDS) {
      group = [];
    }
  }
  return out;
}

/**
 * The sentence a saved word came from: the whole sentence around the line starting at
 * `at` when it has a good length, else that line alone.
 */
export function sentenceAt(videoId: string, title: string, cues: readonly Cue[], at: number): DictationItem | null {
  let idx = -1;
  let best = Infinity;
  cues.forEach((c, i) => {
    const d = Math.abs(c.s - at);
    if (d < best) {
      best = d;
      idx = i;
    }
  });
  if (idx < 0 || best > 1) return null;
  const line = cues[idx]!;
  for (const s of sentencesFromCues(videoId, title, cues)) {
    const first = cues.findIndex((c) => c.i === s.cue);
    if (first <= idx && s.end >= line.e - 0.01) return { ...s, fromSavedWord: true };
  }
  const single = item(videoId, title, [line], line.en.trim(), true);
  return single && { ...single, fromSavedWord: true };
}

/** A small seeded random generator (mulberry32): the same day gives the same order. */
export function seeded(seed: number): () => number {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

function shuffle<T>(list: T[], rnd: () => number): T[] {
  for (let i = list.length - 1; i > 0; i--) {
    const j = Math.floor(rnd() * (i + 1));
    [list[i], list[j]] = [list[j]!, list[i]!];
  }
  return list;
}

/** A number for a string (the video id joins the day seed for one video's dictation). */
export function hashString(s: string): number {
  let h = 0;
  for (let i = 0; i < s.length; i++) h = (Math.imul(h, 31) + s.charCodeAt(i)) | 0;
  return h;
}

/**
 * Orders the day's sentences: sentences of saved words first, then the others
 * alternating between videos, each part shuffled with `seed` (stable for a day, so
 * leaving and coming back keeps the order). Sentences done recently go last.
 */
export function orderDictation(o: {
  saved: readonly DictationItem[];
  others: readonly DictationItem[];
  recent: ReadonlySet<string>;
  seed: number;
  max?: number;
}): DictationItem[] {
  const rnd = seeded(o.seed);
  const seen = new Set<string>();
  const uniq = (l: readonly DictationItem[]) =>
    l.filter((i) => {
      const k = itemKey(i);
      if (seen.has(k)) return false;
      seen.add(k);
      return true;
    });
  const first = shuffle(uniq(o.saved), rnd);
  const byVideo = new Map<string, DictationItem[]>();
  for (const i of uniq(o.others)) byVideo.set(i.videoId, [...(byVideo.get(i.videoId) ?? []), i]);
  const lists = [...byVideo.values()].map((l) => shuffle(l, rnd));
  const mixed: DictationItem[] = [];
  const longest = Math.max(0, ...lists.map((l) => l.length));
  for (let round = 0; round < longest; round++) for (const l of lists) if (round < l.length) mixed.push(l[round]!);
  const all = [...first, ...mixed];
  const fresh = all.filter((i) => !o.recent.has(itemKey(i)));
  const old = all.filter((i) => o.recent.has(itemKey(i)));
  return [...fresh, ...old].slice(0, o.max ?? 40);
}

/** How many videos sentences are taken from at most. */
export const MAX_VIDEOS = 6;

/**
 * The videos to take sentences from: those of saved words, then the ones watched
 * lately, then (for a new learner) the library's own picks; or just `only`.
 */
export function dictationSources(o: { only?: string; savedVideos: readonly string[]; watched: readonly string[]; library: readonly string[] }): string[] {
  if (o.only) return [o.only];
  return [...new Set([...o.savedVideos, ...o.watched, ...o.library].filter(Boolean))].slice(0, MAX_VIDEOS);
}

/** The day seed: the same order all day, a new one tomorrow (local day "2026-12-19"). */
export const daySeed = (day: string, only?: string) => hashString(day) + (only ? hashString(only) : 0);
