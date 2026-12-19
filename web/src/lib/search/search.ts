import type { Clip } from '@/lib/catalog/clips';
import type { VideoCard } from '@/lib/catalog/types';
import { TOPICS } from '@/lib/catalog/topics';
import type { ChannelSummary, Library } from '@/lib/data/library';
import { fitOf, type Level } from '@/lib/level';
import { normalizeWord } from '@/lib/words/tokenize';

/**
 * Search over the library in the browser (the static preview; the API build asks the
 * Go API's /v1/search instead). Titles, channels, topics and every subtitle line are
 * searched; a word matches all its forms ("resources" finds "resource").
 */

/** public/data/search.json, written by scripts/prepare-data.mjs. */
export interface SearchIndex {
  videos: { id: string; cues: { i: number; s: number; en: string; vi: string }[] }[];
  forms: Record<string, string>;
}

type Raw = Record<string, unknown>;
const isObj = (v: unknown): v is Raw => !!v && typeof v === 'object' && !Array.isArray(v);

export function toSearchIndex(raw: unknown): SearchIndex {
  const r = isObj(raw) ? raw : {};
  const videos = (Array.isArray(r.videos) ? r.videos : []).filter(isObj).map((v) => ({
    id: String(v.id),
    cues: (Array.isArray(v.cues) ? v.cues : [])
      .filter((c): c is unknown[] => Array.isArray(c) && typeof c[2] === 'string')
      .map((c) => ({ i: Number(c[0]) || 0, s: Number(c[1]) || 0, en: c[2] as string, vi: typeof c[3] === 'string' ? c[3] : '' })),
  }));
  const forms: Record<string, string> = {};
  if (isObj(r.forms)) for (const [k, v] of Object.entries(r.forms)) if (typeof v === 'string') forms[k] = v;
  return { videos, forms };
}

// Hyphens split words here ("Long-Lasting" is "long" + "lasting"); apostrophes don't.
const WORDS = /[\p{L}\p{N}]+(?:['’][\p{L}\p{N}]+)*/gu;

/** Normalised words of a text, with where each one is. */
export function wordsIn(text: string): { key: string; start: number; end: number }[] {
  return [...text.matchAll(WORDS)].map((m) => ({ key: normalizeWord(m[0]), start: m.index, end: m.index + m[0].length }));
}

/** The query's words, at most 8, without repeats. */
export function queryTerms(q: string): string[] {
  return [...new Set(wordsIn(q.slice(0, 120)).map((w) => w.key))].slice(0, 8);
}

export type SearchType = 'all' | 'videos' | 'clips' | 'channels' | 'words';
export type LevelFilter = 'any' | 'easy' | 'fit' | 'challenge';
export type LengthFilter = 'any' | 'short' | 'medium' | 'long';
export type SortBy = 'relevance' | 'newest';

export interface SearchOptions {
  level: Level;
  levelFilter: LevelFilter;
  length: LengthFilter;
  sort: SortBy;
}

export interface VideoHit {
  video: VideoCard;
  score: number;
  /** Times the query's words are said in the video. */
  count: number;
  /** The best matching subtitle line. */
  line: { i: number; s: number; en: string; vi: string } | null;
}

export interface WordHit {
  /** The dictionary key ("resource" for "resources"). */
  lemma: string;
  /** A video that says it: its dictionary slice holds the entry. */
  videoId: string;
  count: number;
  videos: number;
  clips: number;
}

export interface SearchResult {
  terms: string[];
  /** all: every word matched; any: nothing had every word, so any word counts. */
  match: 'all' | 'any';
  videos: VideoHit[];
  channels: ChannelSummary[];
  clips: Clip[];
  word: WordHit | null;
}

interface Prepared {
  /** Per video: the dictionary key of every word of every line. */
  lines: Map<string, { cue: SearchIndex['videos'][number]['cues'][number]; keys: string[] }[]>;
}

const prepared = new WeakMap<SearchIndex, Prepared>();

function prepare(index: SearchIndex): Prepared {
  let p = prepared.get(index);
  if (!p) {
    const key = (w: string) => index.forms[w] ?? w;
    p = { lines: new Map(index.videos.map((v) => [v.id, v.cues.map((cue) => ({ cue, keys: wordsIn(cue.en).map((w) => key(w.key)) }))])) };
    prepared.set(index, p);
  }
  return p;
}

const LENGTH: Record<Exclude<LengthFilter, 'any'>, (sec: number) => boolean> = {
  short: (s) => s < 600,
  medium: (s) => s >= 600 && s <= 1200,
  long: (s) => s > 1200,
};

function keep(v: VideoCard, o: SearchOptions): boolean {
  if (o.length !== 'any' && !LENGTH[o.length](v.durationSec)) return false;
  if (o.levelFilter === 'any') return true;
  const f = fitOf(v.cefr, o.level);
  return o.levelFilter === 'challenge' ? f === 'stretch' || f === 'hard' : f === o.levelFilter;
}

/** Searches the library. An empty query finds nothing. */
export function searchLibrary(lib: Library, index: SearchIndex, q: string, o: SearchOptions): SearchResult {
  const terms = queryTerms(q);
  const empty: SearchResult = { terms, match: 'all', videos: [], channels: [], clips: [], word: null };
  if (terms.length === 0) return empty;
  const { lines } = prepare(index);
  const key = (w: string) => index.forms[w] ?? w;
  const keys = terms.map(key);

  const scored = lib.videos.map((video) => {
    const title = new Set(wordsIn(video.title).map((w) => key(w.key)));
    const channel = new Set(wordsIn(video.channel.title).map((w) => key(w.key)));
    const topics = new Set(TOPICS.filter((t) => video.topicIds.includes(t.id)).flatMap((t) => wordsIn(`${t.slug} ${t.name}`).map((w) => w.key)));
    const said = keys.map(() => 0);
    let line: VideoHit['line'] = null;
    let lineHits = 0;
    for (const l of lines.get(video.id) ?? []) {
      let hits = 0;
      keys.forEach((k, i) => {
        const n = l.keys.filter((x) => x === k).length;
        said[i]! += n;
        if (n) hits++;
      });
      if (hits > lineHits) {
        lineHits = hits;
        line = { i: l.cue.i, s: l.cue.s, en: l.cue.en, vi: l.cue.vi };
      }
    }
    let score = 0;
    let matched = 0;
    keys.forEach((k, i) => {
      const inTitle = title.has(k);
      const inChannel = channel.has(k);
      const inTopic = topics.has(k);
      const n = said[i]!;
      if (inTitle || inChannel || inTopic || n > 0) matched++;
      score += (inTitle ? 10 : 0) + (inChannel ? 6 : 0) + (inTopic ? 4 : 0) + Math.min(n, 20);
    });
    return { hit: { video, score, count: said.reduce((a, b) => a + b, 0), line }, matched, titleHit: keys.some((k) => title.has(k)) };
  });

  const all = scored.filter((x) => x.matched === keys.length);
  const match: SearchResult['match'] = all.length === 0 && keys.length > 1 ? 'any' : 'all';
  const found = match === 'all' ? all : scored.filter((x) => x.matched > 0);
  // Stable: equal scores keep the library's order.
  const byScore = [...found].sort((a, b) => b.hit.score - a.hit.score);

  const videos = byScore
    .map((x) => x.hit)
    .filter((h) => keep(h.video, o))
    .sort((a, b) => (o.sort === 'newest' ? b.video.publishedAt.localeCompare(a.video.publishedAt) : 0));

  // Channels: a title match, or the channel of a listed video (it passed the filters) whose title matches.
  const channelTitle = (c: ChannelSummary) => new Set(wordsIn(c.title).map((w) => key(w.key)));
  const fromTitles = new Set(byScore.filter((x) => x.titleHit && keep(x.hit.video, o)).map((x) => x.hit.video.channel.id));
  // A level or length filter also hides channels with no video left to show.
  const listed = new Set(lib.videos.filter((v) => keep(v, o)).map((v) => v.channel.id));
  const channels = lib.channels
    .filter((c) => listed.has(c.id) && (fromTitles.has(c.id) || keys.every((k) => channelTitle(c).has(k))))
    .sort((a, b) => order(byScore, a.id) - order(byScore, b.id))
    .slice(0, 3);

  // Clips: one of their lines says a query word, or their title does.
  const hitVideos = new Map(videos.map((h, i) => [h.video.id, i]));
  const clips = lib.clips
    .filter((c) => hitVideos.has(c.videoId))
    .filter((c) => {
      const inTitle = wordsIn(c.title).some((w) => keys.includes(key(w.key)));
      return inTitle || (lines.get(c.videoId) ?? []).some((l) => l.cue.i >= c.firstCue && l.cue.i <= c.lastCue && l.keys.some((k) => keys.includes(k)));
    })
    .sort((a, b) => hitVideos.get(a.videoId)! - hitVideos.get(b.videoId)! || a.start - b.start);

  // The word itself, when the query is one word the subtitles use.
  let word: WordHit | null = null;
  if (keys.length === 1) {
    const k = keys[0]!;
    let count = 0;
    let first = '';
    let inVideos = 0;
    for (const v of index.videos) {
      const n = lines.get(v.id)!.reduce((a, l) => a + l.keys.filter((x) => x === k).length, 0);
      if (n === 0) continue;
      count += n;
      inVideos++;
      first ||= v.id;
    }
    if (count > 0) word = { lemma: k, videoId: first, count, videos: inVideos, clips: clips.length };
  }

  // Nothing in English: a Vietnamese query ("tài nguyên") finds the lines whose
  // Vietnamese subtitle says it.
  if (found.length === 0) return searchVietnamese(lib, lines, q, o, terms);
  return { terms, match, videos, channels, clips, word };
}

const fold = (s: string) => s.normalize('NFC').toLowerCase().replace(/\s+/g, ' ').trim();

function searchVietnamese(lib: Library, lines: Prepared['lines'], q: string, o: SearchOptions, terms: string[]): SearchResult {
  const phrase = fold(q);
  const said = (l: { cue: { vi: string } }) => fold(l.cue.vi).includes(phrase);
  const videos: VideoHit[] = [];
  for (const video of lib.videos) {
    if (!keep(video, o)) continue;
    const hits = (lines.get(video.id) ?? []).filter(said);
    if (hits.length === 0) continue;
    const c = hits[0]!.cue;
    videos.push({ video, score: hits.length, count: hits.length, line: { i: c.i, s: c.s, en: c.en, vi: c.vi } });
  }
  videos.sort((a, b) => (o.sort === 'newest' ? b.video.publishedAt.localeCompare(a.video.publishedAt) : b.score - a.score));
  const order = new Map(videos.map((h, i) => [h.video.id, i]));
  const clips = lib.clips
    .filter((c) => order.has(c.videoId) && lines.get(c.videoId)!.some((l) => l.cue.i >= c.firstCue && l.cue.i <= c.lastCue && said(l)))
    .sort((a, b) => order.get(a.videoId)! - order.get(b.videoId)! || a.start - b.start);
  return { terms, match: 'all', videos, channels: [], clips, word: null };
}

// Every listed channel has a matching video (its title is part of the score).
const order = (hits: { hit: VideoHit }[], channelId: string) => hits.findIndex((x) => x.hit.video.channel.id === channelId);

/** Splits text into plain and highlighted parts: words matching the query (any form). */
export function highlight(text: string, terms: readonly string[], forms: Record<string, string>): { text: string; hit: boolean }[] {
  const keys = new Set(terms.map((t) => forms[t] ?? t));
  const out: { text: string; hit: boolean }[] = [];
  let pos = 0;
  for (const w of wordsIn(text)) {
    if (!keys.has(forms[w.key] ?? w.key)) continue;
    if (w.start > pos) out.push({ text: text.slice(pos, w.start), hit: false });
    out.push({ text: text.slice(w.start, w.end), hit: true });
    pos = w.end;
  }
  if (pos < text.length) out.push({ text: text.slice(pos), hit: false });
  return out;
}

/** Edit distance, stopping early past `max`. */
export function distance(a: string, b: string, max = 2): number {
  if (Math.abs(a.length - b.length) > max) return max + 1;
  let prev = Array.from({ length: b.length + 1 }, (_, j) => j);
  for (let i = 1; i <= a.length; i++) {
    const cur = [i];
    let best = i;
    for (let j = 1; j <= b.length; j++) {
      const v = Math.min(prev[j]! + 1, cur[j - 1]! + 1, prev[j - 1]! + (a[i - 1] === b[j - 1] ? 0 : 1));
      cur.push(v);
      best = Math.min(best, v);
    }
    if (best > max) return max + 1;
    prev = cur;
  }
  return prev[b.length]!;
}

/** "Did you mean …?": each unknown word swapped for the most used close word, or null. */
export function didYouMean(lib: Library, index: SearchIndex, q: string): string | null {
  const terms = queryTerms(q);
  const freq = new Map<string, number>();
  const add = (text: string, n = 1) => {
    for (const w of wordsIn(text)) freq.set(w.key, (freq.get(w.key) ?? 0) + n);
  };
  for (const v of lib.videos) add(`${v.title} ${v.channel.title}`, 5);
  for (const v of index.videos) for (const c of v.cues) add(c.en);
  let changed = false;
  const fixed = terms.map((t) => {
    if (freq.has(t)) return t;
    const max = t.length <= 4 ? 1 : 2;
    let best: { w: string; d: number; n: number } | null = null;
    for (const [w, n] of freq) {
      if (w.length < 3) continue;
      const d = distance(t, w, max);
      if (d <= max && (!best || d < best.d || (d === best.d && n > best.n))) best = { w, d, n };
    }
    if (!best) return t;
    changed = true;
    return best.w;
  });
  return changed ? fixed.join(' ') : null;
}

const TRY = ['productivity', 'resources', 'focus', 'money', 'science', 'phone', 'country', 'history', 'camera', 'battery'];

/** Up to four example searches that find something in this library. */
export function tryTerms(lib: Library, index: SearchIndex): string[] {
  const o: SearchOptions = { level: 'B2', levelFilter: 'any', length: 'any', sort: 'relevance' };
  return TRY.filter((q) => searchLibrary(lib, index, q, o).videos.length > 0).slice(0, 4);
}
