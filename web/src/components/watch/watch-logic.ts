import type { Clip } from '@/lib/catalog/clips';
import type { Cue, VideoCard } from '@/lib/catalog/types';
import type { Library } from '@/lib/data/library';
import { fitOf, LEVELS, type Level } from '@/lib/level';
import { lemmaOf, type Dict, type VocabWord } from '@/lib/words/dict';
import { tokenize } from '@/lib/words/tokenize';

// ---------- Up next ----------

export type UpNextFilter = 'all' | 'level' | 'channel' | 'clips';
export type UpNextItem = { kind: 'video'; video: VideoCard } | { kind: 'clip'; clip: Clip; video: VideoCard };

const FIT_ORDER = { fit: 0, stretch: 1, easy: 2, hard: 3 } as const;

/** Other videos, best for the learner first: at their level, a little challenge, easy, hard; then sharing a topic. */
export function rankedVideos(videos: readonly VideoCard[], current: VideoCard, level: Level): VideoCard[] {
  const topics = new Set(current.topicIds);
  const shared = (v: VideoCard) => Number(!v.topicIds.some((t) => topics.has(t)));
  return videos
    .filter((v) => v.id !== current.id)
    .map((v, i) => ({ v, i }))
    .sort((a, b) => FIT_ORDER[fitOf(a.v.cefr, level)] - FIT_ORDER[fitOf(b.v.cefr, level)] || shared(a.v) - shared(b.v) || a.i - b.i)
    .map(({ v }) => v);
}

/**
 * The Up next column. "All" starts with two clips cut from this video (short practice),
 * then the other videos ranked for the learner; the chips narrow it down.
 */
export function upNext(lib: Library, current: VideoCard, level: Level, filter: UpNextFilter): UpNextItem[] {
  const byId = new Map(lib.videos.map((v) => [v.id, v]));
  const clipItem = (clip: Clip): UpNextItem => ({
    kind: 'clip',
    clip,
    video: byId.get(clip.videoId)!,
  });
  const here = lib.clips.filter((c) => c.videoId === current.id);
  const videos = rankedVideos(lib.videos, current, level).map((video): UpNextItem => ({ kind: 'video', video }));
  switch (filter) {
    case 'all':
      return [...here.slice(0, 2).map(clipItem), ...videos];
    case 'level':
      return videos.filter((x) => fitOf(x.video.cefr, level) === 'fit' || fitOf(x.video.cefr, level) === 'stretch');
    case 'channel':
      // A channel with one video in the catalog still has its clips to offer.
      return [
        ...videos.filter((x) => x.video.channel.id === current.channel.id),
        ...lib.clips.filter((c) => byId.get(c.videoId)?.channel.id === current.channel.id).map(clipItem),
      ];
    case 'clips':
      return [...here, ...lib.clips.filter((c) => c.videoId !== current.id && byId.has(c.videoId))].map(clipItem);
  }
}

/** The video autoplay goes to when this one ends. */
export function nextVideo(lib: Library, current: VideoCard, level: Level): VideoCard | null {
  return rankedVideos(lib.videos, current, level)[0] ?? null;
}

// ---------- Level panel and words ----------

/** Bars of the 10-step level meter that are filled (catalog level is 1..10). */
export const levelBars = (level: number) => Math.max(1, Math.min(10, Math.round(level)));

/** "New words for you": the video's ranked words for this level, minus the ones already saved. */
export function newWordsFor<T extends VocabWord>(vocab: readonly T[], level: Level, saved: ReadonlySet<string>, limit = 5): T[] {
  const b1 = LEVELS.indexOf('B1');
  const everydayKnown = LEVELS.indexOf(level) >= b1;
  return vocab.filter((w) => !(everydayKnown && w.tier === 2) && !saved.has(w.lemma)).slice(0, limit);
}

/** First meaning of a gloss for a chip ("ngân sách; dự toán" -> "ngân sách"), like vocab.ShortGloss. */
export function shortGloss(meaning: string): string {
  let m = meaning.trim();
  const cut = m.search(/[;,/]/);
  if (cut > 0) m = m.slice(0, cut).trim();
  const paren = m.indexOf(' (');
  if (paren > 0) m = m.slice(0, paren).trim();
  const chars = [...m];
  return chars.length > 28 ? `${chars.slice(0, 27).join('').trim()}…` : m;
}

/** Indexes of the cues where `lemma` is said (any of its forms). */
export function cuesWith(cues: readonly Cue[], dict: Dict, lemma: string): number[] {
  const out: number[] = [];
  cues.forEach((c, i) => {
    if (tokenize(c.en).some((t) => t.word && lemmaOf(dict, t.word) === lemma)) out.push(i);
  });
  return out;
}

/** "Also at 0:07": another sentence with the word, the nearest earlier one first, else the next later one. */
export function alsoAt(cues: readonly Cue[], dict: Dict, lemma: string, current: number): number | null {
  const at = cuesWith(cues, dict, lemma).filter((i) => i !== current);
  const before = at.filter((i) => i < current);
  return before.length ? before[before.length - 1]! : (at[0] ?? null);
}

// ---------- Keyboard ----------

export type KeyAction =
  | 'play'
  | 'prev'
  | 'next'
  | 'loop'
  | 'autoPause'
  | 'slower'
  | 'faster'
  | 'en'
  | 'vi'
  | 'save'
  | 'close'
  | 'full'
  | 'theater'
  | 'mute'
  | 'captions'
  | 'help';

const KEYS: Record<string, KeyAction> = {
  ' ': 'play',
  k: 'play',
  arrowleft: 'prev',
  arrowright: 'next',
  r: 'loop',
  a: 'autoPause',
  '[': 'slower',
  ']': 'faster',
  e: 'en',
  v: 'vi',
  s: 'save',
  escape: 'close',
  f: 'full',
  t: 'theater',
  m: 'mute',
  c: 'captions',
  '?': 'help',
};

/**
 * The Watch page action for a key press, or null when the key isn't ours: modifier
 * shortcuts, typing in a field, and Space / Enter on a focused button or link (they
 * press it) are left alone. Arrows inside a slider move the slider.
 */
export function keyAction(e: Pick<KeyboardEvent, 'key' | 'ctrlKey' | 'metaKey' | 'altKey'>, target: EventTarget | null): KeyAction | null {
  if (e.ctrlKey || e.metaKey || e.altKey) return null;
  const el = target instanceof Element ? target : null;
  if (el?.closest('input, textarea, select, [contenteditable="true"], [aria-modal="true"]')) return null;
  const key = e.key.length === 1 ? e.key.toLowerCase() : e.key.toLowerCase();
  if (key === ' ' && el?.closest('button, a[href], [role="button"], [role="tab"], [role="switch"]')) return null;
  if ((key === 'arrowleft' || key === 'arrowright') && el?.closest('[role="slider"], [role="tablist"]')) return null;
  return KEYS[key] ?? null;
}

// ---------- Word card placement ----------

export interface Box {
  left: number;
  top: number;
  width: number;
  height: number;
}

export interface Placement {
  left: number;
  top: number;
  /** Arrow pointing at the word: down (card above the captions) or up (card under the video). */
  arrow: 'down' | 'up' | null;
  /** Arrow x inside the card. */
  arrowX: number;
  /** The tallest the card may be (the visible band; it scrolls inside beyond that). */
  maxHeight?: number;
}

/**
 * Where the word card goes (viewport coordinates), from the approved design:
 * - player 880 px wide or more: inside the video at its right edge, above the captions;
 * - 1000 px viewport or more: beside the video, over the Up next column;
 * - narrower: under the video, its arrow pointing at the word.
 * Phones (< 700 px) use a bottom sheet instead and don't call this.
 */
export function placeWordCard(o: {
  player: Box;
  word: Box;
  captionsTop: number;
  viewport: number;
  card: { width: number; height: number };
  /** The visible band (below the sticky header, above the bottom): the card stays inside it. */
  band?: { top: number; bottom: number };
  /** Full screen: only the player shows, so the card always sits in it, above the captions. */
  full?: boolean;
}): Placement {
  const p = o.full ? placeOverCaptions(o) : placeInPlayer(o);
  // Full screen: the room above the captions (a taller card scrolls inside), never over the word.
  const band = o.full ? { top: 8, bottom: o.captionsTop - 14 } : o.band;
  if (!band) return p;
  const top = Math.max(band.top, Math.min(p.top, band.bottom - o.card.height));
  const maxHeight = band.bottom - band.top;
  // Moved to stay on screen: the arrow would no longer point at the word.
  return top === p.top ? { ...p, maxHeight } : { ...p, top, arrow: null, maxHeight };
}

/** Full screen: by the word, above the captions, inside the screen (8 px margins). */
function placeOverCaptions(o: { word: Box; captionsTop: number; viewport: number; card: { width: number; height: number } }): Placement {
  const wx = o.word.left + o.word.width / 2;
  const left = Math.max(Math.min(wx - o.card.width / 2, o.viewport - 8 - o.card.width), 8);
  return { left, top: o.captionsTop - 14 - o.card.height, arrow: 'down', arrowX: wx - left };
}

/** Narrow players on narrow screens (tablets in portrait) get the card under the video. */
export const cardUnderVideo = (playerWidth: number, viewport: number) => playerWidth < 880 && viewport < 1000;

function placeInPlayer(o: { player: Box; word: Box; captionsTop: number; viewport: number; card: { width: number; height: number } }): Placement {
  const { player, word, card } = o;
  const wx = word.left + word.width / 2;
  if (player.width >= 880) {
    const left = player.left + player.width - 16 - card.width;
    const top = Math.max(player.top + 16, o.captionsTop - 14 - card.height);
    const ax = wx - left;
    const arrow = ax > 28 && ax < card.width - 28 && top + card.height < o.captionsTop ? 'down' : null;
    return { left, top, arrow, arrowX: ax };
  }
  if (!cardUnderVideo(player.width, o.viewport))
    return {
      left: player.left + player.width + 12,
      top: player.top,
      arrow: null,
      arrowX: 0,
    };
  const left = Math.min(Math.max(wx - card.width / 2, 16), o.viewport - 16 - card.width);
  return {
    left,
    top: player.top + player.height + 10,
    arrow: 'up',
    arrowX: wx - left,
  };
}

/** Hours and minutes until local midnight (when free lookups reset). */
export function untilMidnight(now: Date): { h: number; m: number } {
  const next = new Date(now);
  next.setHours(24, 0, 0, 0);
  const min = Math.max(1, Math.ceil((next.getTime() - now.getTime()) / 60_000));
  return { h: Math.floor(min / 60), m: min % 60 };
}

/** The description split into text and web links (http/https only), for clickable links. */
export function linkParts(text: string): { text: string; href?: string }[] {
  const out: { text: string; href?: string }[] = [];
  let last = 0;
  for (const m of text.matchAll(/https?:\/\/[^\s<>"]+/g)) {
    // Trailing punctuation ends the sentence, not the link.
    const url = m[0].replace(/[.,;:!?)\]']+$/, '');
    if (m.index > last) out.push({ text: text.slice(last, m.index) });
    out.push({ text: url, href: url });
    last = m.index + url.length;
  }
  if (last < text.length) out.push({ text: text.slice(last) });
  return out;
}
