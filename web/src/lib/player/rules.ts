import type { Cue } from '@/lib/catalog/types';

/**
 * Index of the cue playing at `t` (binary search), or -1 before the first cue. Between
 * two cues the previous one stays current, so the captions don't flicker in short pauses.
 * Port of cueIndexAt in app/lib/features/player/player_session.dart.
 */
export function cueIndexAt(cues: readonly Pick<Cue, 's'>[], t: number): number {
  if (cues.length === 0 || t < cues[0]!.s) return -1;
  let lo = 0;
  let hi = cues.length - 1;
  while (lo < hi) {
    const mid = (lo + hi + 1) >> 1;
    if (cues[mid]!.s <= t) lo = mid;
    else hi = mid - 1;
  }
  return lo;
}

export type RuleAction = { kind: 'none' } | { kind: 'pause' } | { kind: 'seek'; to: number } | { kind: 'pauseAndSeek'; to: number };

const NONE: RuleAction = { kind: 'none' };

/**
 * Learning-mode playback on top of the YouTube player: loop one sentence, pause after
 * each sentence. Pure logic (port of SentenceRules in player_session.dart); the player
 * feeds it positions and carries out the actions. Loop wins over Auto-pause: the line
 * jumps back with a seek and never pauses, so YouTube's paused overlay never shows.
 */
export class SentenceRules {
  loop = false;
  autoPause = false;
  private last = -1;
  private pausedAt: number | null = null;

  onPosition(cues: readonly Pick<Cue, 's' | 'e'>[], t: number, playing: boolean): RuleAction {
    const i = cueIndexAt(cues, t);
    if (!playing || i < 0) {
      this.last = i;
      return NONE;
    }
    if (this.loop && this.last >= 0 && this.last < cues.length) {
      const looping = cues[this.last]!;
      if (t >= looping.e - 0.05 || i > this.last) return { kind: 'seek', to: looping.s };
      this.last = i;
      return NONE;
    }
    const cue = cues[i]!;
    if (this.autoPause && t >= cue.e - 0.08 && this.pausedAt !== i) {
      this.pausedAt = i;
      this.last = i;
      return { kind: 'pause' };
    }
    if (this.autoPause && i > this.last && this.last >= 0 && this.pausedAt !== this.last) {
      // Jumped past the end between two ticks (a gap after the line): pause at its end.
      const prev = this.last;
      this.pausedAt = prev;
      this.last = i;
      return { kind: 'pauseAndSeek', to: cues[prev]!.e - 0.05 };
    }
    this.last = i;
    return NONE;
  }

  resetAfterSeek(): void {
    this.last = -1;
    this.pausedAt = null;
  }

  /** The loop anchor: the sentence Loop repeats (set when Loop turns on or on a jump). */
  anchor(i: number): void {
    this.last = i;
  }
}

/**
 * What the player draws over the YouTube iframe. YouTube's own UI at the top and bottom
 * edges never shows because the iframe is taller than the box and cropped (cropFrame), so
 * no part of the video itself is ever covered:
 * - before the first play, in the last END_SCREEN_S seconds and at the end: the thumbnail
 *   covers the whole box (YouTube draws its end-screen cards, links to other videos and the
 *   channel, inside the picture there; the sound and our captions go on);
 * - while paused: a dimmed frame under our own play button;
 * - otherwise, and during an ad: nothing.
 */
export interface ChromeMask {
  thumbnail: boolean;
  dim: boolean;
}

export type YtState = 'unstarted' | 'ended' | 'playing' | 'paused' | 'buffering' | 'cued' | 'unknown';

const mask = (m: Partial<ChromeMask>): ChromeMask => ({ thumbnail: false, dim: false, ...m });

/** YouTube shows end-screen cards in at most the last 20 s of a video. */
export const END_SCREEN_S = 20;

export function chromeMaskFor(o: { state: YtState; started: boolean; ad?: boolean; left?: number }): ChromeMask {
  if (o.ad) return mask({});
  if (!o.started || o.state === 'ended' || (o.left ?? Infinity) <= END_SCREEN_S) return mask({ thumbnail: true });
  return mask({ dim: o.state === 'paused' });
}

/** Where the iframe goes in a w × h box (px, relative to the box). */
export interface Frame {
  left: number;
  top: number;
  width: number;
  height: number;
}

/**
 * The YouTube iframe, cropped: exactly as wide as the 16:9 video fits in the box and taller
 * than it by `extra` above and below. YouTube fits its video by width, so the whole picture
 * lands on the box's video area, and its own UI pinned to the iframe's edges (title bar,
 * "Includes paid promotion", its captions and buttons) falls in the part outside the box,
 * which the box clips. `extra` covers that UI on phones (about 60 px) and grows with the
 * player, as YouTube's UI does. In a box much taller than the video (fullscreen on a phone
 * or tablet held upright) the iframe still reaches past the box's own edges, so YouTube's UI
 * never lands in the letterbox. During an ad the iframe is the box (the Skip button stays
 * in reach).
 */
/** YouTube's UI at the iframe's edges is about 60 px tall on phones. */
const MIN_EXTRA = 64;

export function cropFrame(w: number, h: number, ad = false): Frame {
  if (ad || w <= 0 || h <= 0) return { left: 0, top: 0, width: w, height: h };
  const vw = Math.min(w, (h * 16) / 9);
  const vh = (vw * 9) / 16;
  const height = Math.max(vh + 2 * Math.round(Math.max(MIN_EXTRA, vh * 0.25)), h + 2 * MIN_EXTRA);
  return { left: (w - vw) / 2, top: (h - height) / 2, width: vw, height };
}

/** Speeds offered by the Speed button, slowest first. */
export const SPEEDS = [0.5, 0.75, 0.9, 1, 1.25, 1.5] as const;

/** One step slower (-1) or faster (+1) than `rate`, clamped to SPEEDS. */
export function stepSpeed(rate: number, dir: -1 | 1): number {
  const i = SPEEDS.findIndex((s) => s >= rate - 1e-6);
  const at = i < 0 ? SPEEDS.length - 1 : i;
  return SPEEDS[Math.min(SPEEDS.length - 1, Math.max(0, at + dir))]!;
}

/** "1x", "0.75x". */
export const speedLabel = (rate: number) => `${rate}x`;

/** "0:26", "1:02:03": whole seconds, rounded down (the player clock). */
export function clock(sec: number): string {
  const s = Math.max(0, Math.floor(sec));
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  const ss = String(s % 60).padStart(2, '0');
  return h ? `${h}:${String(m).padStart(2, '0')}:${ss}` : `${m}:${ss}`;
}

/** Cue stamps in the transcript: rounded to the nearest second, so the current line matches the clock. */
export const stamp = (sec: number) => clock(Math.round(sec));
