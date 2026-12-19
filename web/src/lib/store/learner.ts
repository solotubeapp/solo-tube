import { DEFAULT_LEVEL, parseLevel, type Level } from '@/lib/level';
import { freshCard, scheduler, type CardState, type FsrsCard, type Rating } from '@/lib/words/fsrs';

/**
 * Everything a learner builds up on the web without an account: settings, saved words,
 * today's lookups, watch progress, follows, saved clips and daily minutes. Kept in this
 * browser (localStorage) until sign-in opens with the app; then it is merged into the
 * account. One versioned JSON document, validated on read, so a corrupt or old value
 * can never break a page.
 */

export const FREE = { lookupsPerDay: 20, savedWords: 50, aiExplains: 5, dailyGoalMin: 15, dictationPerDay: 5 } as const;

export interface Settings {
  level: Level;
  levelPicked: boolean;
  showEn: boolean;
  showVi: boolean;
  rate: number;
  autoPause: boolean;
  followAlong: boolean;
  autoplay: boolean;
}

export interface SavedWord {
  lemma: string;
  /** The form that was clicked ("resources"). */
  word: string;
  videoId: string;
  /** Start of the sentence it was saved from, in seconds. */
  t: number;
  en: string;
  vi: string;
  savedAt: number;
  /** Flashcard schedule; none until the first review (a new word is due at once). */
  card?: FsrsCard;
}

export interface Progress {
  t: number;
  dur: number;
  at: number;
}

export interface LearnerState {
  settings: Settings;
  words: SavedWord[];
  lookups: { day: string; lemmas: string[] };
  aiUsed: number;
  progress: Record<string, Progress>;
  follows: string[];
  savedClips: string[];
  savedVideos: string[];
  /** Seconds watched per local day ("2026-12-19"). */
  minutes: Record<string, number>;
  /** Dictation: sentences (videoId:cue) done today, and the ones done lately, newest last. */
  dictation: { day: string; keys: string[]; recent: string[] };
  /** Local days with practice that isn't watching (dictation), for the streak. */
  practiced: string[];
}

export const DEFAULT_SETTINGS: Settings = {
  level: DEFAULT_LEVEL,
  levelPicked: false,
  showEn: true,
  showVi: true,
  rate: 1,
  autoPause: false,
  followAlong: true,
  autoplay: true,
};

export const emptyState = (): LearnerState => ({
  settings: { ...DEFAULT_SETTINGS },
  words: [],
  lookups: { day: '', lemmas: [] },
  aiUsed: 0,
  progress: {},
  follows: [],
  savedClips: [],
  savedVideos: [],
  minutes: {},
  dictation: { day: '', keys: [], recent: [] },
  practiced: [],
});

type Raw = Record<string, unknown>;
const obj = (v: unknown): Raw => (v && typeof v === 'object' && !Array.isArray(v) ? (v as Raw) : {});
const strs = (v: unknown): string[] => (Array.isArray(v) ? v.filter((x): x is string => typeof x === 'string') : []);
const num = (v: unknown, d = 0) => (typeof v === 'number' && Number.isFinite(v) ? v : d);
const bool = (v: unknown, d: boolean) => (typeof v === 'boolean' ? v : d);
const str = (v: unknown) => (typeof v === 'string' ? v : '');

const numOrNull = (v: unknown) => (typeof v === 'number' && Number.isFinite(v) ? v : null);

/** A stored flashcard schedule, or undefined when it is missing or damaged. */
export function parseCard(v: unknown): FsrsCard | undefined {
  const c = obj(v);
  if (typeof c.due !== 'number' || !Number.isFinite(c.due) || ![1, 2, 3].includes(c.state as number)) return undefined;
  return {
    state: c.state as CardState,
    step: numOrNull(c.step),
    stability: numOrNull(c.stability),
    difficulty: numOrNull(c.difficulty),
    due: c.due,
    lastReview: numOrNull(c.lastReview),
    reps: num(c.reps),
    lapses: num(c.lapses),
  };
}

/** Reads a stored document, keeping what is valid and defaulting the rest. */
export function parseState(text: string | null): LearnerState {
  let raw: unknown = null;
  try {
    raw = text ? JSON.parse(text) : null;
  } catch {
    raw = null;
  }
  const r = obj(raw);
  const s = obj(r.settings);
  const d = DEFAULT_SETTINGS;
  const words = (Array.isArray(r.words) ? r.words : [])
    .map(obj)
    .filter((w) => typeof w.lemma === 'string' && w.lemma !== '')
    .map((w): SavedWord => {
      const card = parseCard(w.card);
      return {
        lemma: str(w.lemma),
        word: str(w.word) || str(w.lemma),
        videoId: str(w.videoId),
        t: num(w.t),
        en: str(w.en),
        vi: str(w.vi),
        savedAt: num(w.savedAt),
        ...(card ? { card } : {}),
      };
    });
  const progress: Record<string, Progress> = {};
  for (const [k, v] of Object.entries(obj(r.progress))) {
    const p = obj(v);
    if (typeof p.t === 'number') progress[k] = { t: num(p.t), dur: num(p.dur), at: num(p.at) };
  }
  const minutes: Record<string, number> = {};
  for (const [k, v] of Object.entries(obj(r.minutes))) if (typeof v === 'number' && v > 0) minutes[k] = v;
  const l = obj(r.lookups);
  const dict = obj(r.dictation);
  return {
    settings: {
      level: parseLevel(s.level) ?? d.level,
      levelPicked: bool(s.levelPicked, d.levelPicked),
      showEn: bool(s.showEn, d.showEn),
      showVi: bool(s.showVi, d.showVi),
      rate: num(s.rate, d.rate) || d.rate,
      autoPause: bool(s.autoPause, d.autoPause),
      followAlong: bool(s.followAlong, d.followAlong),
      autoplay: bool(s.autoplay, d.autoplay),
    },
    words,
    lookups: { day: str(l.day), lemmas: strs(l.lemmas) },
    aiUsed: num(r.aiUsed),
    progress,
    follows: strs(r.follows),
    savedClips: strs(r.savedClips),
    savedVideos: strs(r.savedVideos),
    minutes,
    dictation: { day: str(dict.day), keys: strs(dict.keys), recent: strs(dict.recent) },
    practiced: strs(r.practiced),
  };
}

/** Local calendar day of `ms` ("2026-12-19"): lookups and streaks reset at local midnight. */
export function dayOf(ms: number): string {
  const d = new Date(ms);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
}

/** Lookups used today (a word looked up again the same day is free). */
export function lookupsToday(s: LearnerState, now: number): number {
  return s.lookups.day === dayOf(now) ? s.lookups.lemmas.length : 0;
}

export type LookupResult = 'ok' | 'again' | 'limit';

/** Counts a lookup of `lemma`; 'limit' once the free lookups of the day are used. */
export function countLookup(s: LearnerState, lemma: string, now: number): { state: LearnerState; result: LookupResult } {
  const day = dayOf(now);
  const lemmas = s.lookups.day === day ? s.lookups.lemmas : [];
  if (lemmas.includes(lemma)) return { state: s, result: 'again' };
  if (lemmas.length >= FREE.lookupsPerDay) return { state: s, result: 'limit' };
  return { state: { ...s, lookups: { day, lemmas: [...lemmas, lemma] } }, result: 'ok' };
}

export const isSaved = (s: LearnerState, lemma: string) => s.words.some((w) => w.lemma === lemma);

export type SaveResult = 'saved' | 'removed' | 'full';

/** Saves a word, or removes it if it is already saved; 'full' at the free limit. */
export function toggleWord(s: LearnerState, w: Omit<SavedWord, 'savedAt'>, now: number): { state: LearnerState; result: SaveResult } {
  if (isSaved(s, w.lemma)) return { state: { ...s, words: s.words.filter((x) => x.lemma !== w.lemma) }, result: 'removed' };
  if (s.words.length >= FREE.savedWords) return { state: s, result: 'full' };
  return { state: { ...s, words: [{ ...w, savedAt: now }, ...s.words] }, result: 'saved' };
}

/** Due for review: never reviewed yet, or its next review time has come. */
export const isDue = (w: SavedWord, now: number) => !w.card || w.card.due <= now;

export const dueCount = (s: Pick<LearnerState, 'words'>, now: number) => s.words.filter((w) => isDue(w, now)).length;

/** Records a flashcard answer for `lemma` ("Study again" = again, "Got it" = good). */
export function rateWord(s: LearnerState, lemma: string, rating: Rating, now: number, fuzz?: number): LearnerState {
  return { ...s, words: s.words.map((w) => (w.lemma === lemma ? { ...w, card: scheduler.review(w.card ?? freshCard(now), rating, now, fuzz) } : w)) };
}

export const removeWord = (s: LearnerState, lemma: string): LearnerState => ({ ...s, words: s.words.filter((w) => w.lemma !== lemma) });

/** Adds or removes `id` in one of the id lists. */
export function toggleIn(s: LearnerState, key: 'follows' | 'savedClips' | 'savedVideos', id: string): LearnerState {
  const list = s[key];
  return { ...s, [key]: list.includes(id) ? list.filter((x) => x !== id) : [id, ...list] };
}

/** Remembers where a video was left; "done" near the end so it leaves Continue watching. */
export function saveProgress(s: LearnerState, videoId: string, t: number, dur: number, now: number): LearnerState {
  if (t < 3) return s;
  return { ...s, progress: { ...s.progress, [videoId]: { t, dur, at: now } } };
}

export const isFinished = (p: Progress) => p.dur > 0 && p.t >= p.dur * 0.95;

/** Videos to continue, most recent first. */
export function continueWatching(s: Pick<LearnerState, 'progress'>): { id: string; p: Progress }[] {
  return Object.entries(s.progress)
    .filter(([, p]) => !isFinished(p))
    .sort((a, b) => b[1].at - a[1].at)
    .map(([id, p]) => ({ id, p }));
}

/** Adds watched seconds to today. */
export function addWatched(s: LearnerState, seconds: number, now: number): LearnerState {
  if (!(seconds > 0)) return s;
  const day = dayOf(now);
  return { ...s, minutes: { ...s.minutes, [day]: (s.minutes[day] ?? 0) + seconds } };
}

export const minutesToday = (s: LearnerState, now: number) => Math.floor((s.minutes[dayOf(now)] ?? 0) / 60);

/** Days in a row with at least one minute of watching (or a dictation sentence), ending today (or yesterday, until today counts). */
export function streak(s: Pick<LearnerState, 'minutes' | 'practiced'>, now: number): number {
  const active = (ms: number) => (s.minutes[dayOf(ms)] ?? 0) >= 60 || s.practiced.includes(dayOf(ms));
  const DAY = 86_400_000;
  let t = active(now) ? now : now - DAY;
  let n = 0;
  while (active(t)) {
    n++;
    t -= DAY;
  }
  return n;
}

export const setSettings = (s: LearnerState, patch: Partial<Settings>): LearnerState => ({ ...s, settings: { ...s.settings, ...patch } });

/** One AI explain used; false when the free ones are gone. */
export function spendAiExplain(s: LearnerState): { state: LearnerState; ok: boolean } {
  if (s.aiUsed >= FREE.aiExplains) return { state: s, ok: false };
  return { state: { ...s, aiUsed: s.aiUsed + 1 }, ok: true };
}

const RECENT_DICTATION = 300;
const PRACTICED_DAYS = 400;

/** Dictation sentences done today. */
export function dictationUsed(s: Pick<LearnerState, 'dictation'>, now: number): number {
  return s.dictation.day === dayOf(now) ? s.dictation.keys.length : 0;
}

export const dictationLeft = (s: Pick<LearnerState, 'dictation'>, now: number) => Math.max(0, FREE.dictationPerDay - dictationUsed(s, now));

/**
 * Records a checked dictation sentence. The same sentence again the same day is not
 * counted twice (`counted` false). It moves to the end of the recent list either way,
 * and the day counts for the streak.
 */
export function completeDictation(s: LearnerState, key: string, now: number): { state: LearnerState; counted: boolean } {
  const day = dayOf(now);
  const keys = s.dictation.day === day ? s.dictation.keys : [];
  const counted = !keys.includes(key);
  const recent = [...s.dictation.recent.filter((k) => k !== key), key].slice(-RECENT_DICTATION);
  const practiced = s.practiced.includes(day) ? s.practiced : [...s.practiced, day].slice(-PRACTICED_DAYS);
  return { state: { ...s, dictation: { day, keys: counted ? [...keys, key] : keys, recent }, practiced }, counted };
}
