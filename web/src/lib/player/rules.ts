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
 * What the player draws over the YouTube iframe so YouTube's own UI (title bar, avatar,
 * "More videos", logo, link button) is never visible, while covering as little as it
 * can. Port of chromeMaskFor (app/lib/features/player/chrome_mask.dart):
 * - before the first play and at the end: the thumbnail covers the whole box;
 * - for a few seconds after a start, resume or seek, and while buffering: both bands;
 * - while paused: both bands and a dimmed frame under our own play button;
 * - the first seconds of the first play: the top band (YouTube's "paid promotion" label);
 * - during an ad: nothing (the learner must reach YouTube's Skip button).
 */
export interface ChromeMask {
  thumbnail: boolean;
  top: boolean;
  bottom: boolean;
  dim: boolean;
}

export type YtState = 'unstarted' | 'ended' | 'playing' | 'paused' | 'buffering' | 'cued' | 'unknown';

const mask = (m: Partial<ChromeMask>): ChromeMask => ({ thumbnail: false, top: false, bottom: false, dim: false, ...m });

export function chromeMaskFor(o: { state: YtState; started: boolean; recentlySeeked: boolean; firstStartTop: boolean; ad?: boolean }): ChromeMask {
  if (o.ad) return mask({});
  if (!o.started || o.state === 'ended') return mask({ thumbnail: true });
  if (o.state === 'playing') {
    if (o.recentlySeeked) return mask({ top: true, bottom: true });
    return o.firstStartTop ? mask({ top: true }) : mask({});
  }
  if (o.state === 'paused') return mask({ top: true, bottom: true, dim: true });
  return mask({ top: true, bottom: true });
}

/**
 * Band heights for a player box `h` CSS px tall. YouTube's top bar is 52 px and its
 * bottom row 60 px (measured in the iPhone player at a 242 px box); taller boxes keep
 * at least the measured share in case YouTube scales its UI, plus a 3 px margin.
 */
export function chromeBands(h: number): { top: number; bottom: number } {
  const band = (ui: number) => (h <= 0 ? 0 : Math.min(h / 2, Math.max(ui, (ui / 242) * h) + 3));
  return { top: band(52), bottom: band(60) };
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
