import type { Cue } from '@/lib/catalog/types';
import { chromeMaskFor, cueIndexAt, SentenceRules, type ChromeMask, type YtState } from './rules';

/** The part of the YouTube IFrame API player the session uses (YT.Player). */
export interface YtPlayer {
  playVideo(): void;
  pauseVideo(): void;
  seekTo(seconds: number, allowSeekAhead: boolean): void;
  getCurrentTime(): number;
  getDuration(): number;
  setPlaybackRate(rate: number): void;
  mute(): void;
  unMute(): void;
  setVolume?(v: number): void;
  unloadModule?(name: string): void;
  getVideoData?(): { video_id?: string } | undefined;
  destroy(): void;
}

const STATES: Record<number, YtState> = { [-1]: 'unstarted', 0: 'ended', 1: 'playing', 2: 'paused', 3: 'buffering', 5: 'cued' };

/** Everything the player UI draws, as one immutable snapshot. */
export interface PlayerSnapshot {
  ready: boolean;
  yt: YtState;
  started: boolean;
  playing: boolean;
  ended: boolean;
  position: number;
  duration: number;
  /** Index into the cues of the line playing (-1 before the first). */
  index: number;
  rate: number;
  muted: boolean;
  loop: boolean;
  autoPause: boolean;
  ad: boolean;
  /** Clips: playback is held to this part of the video (absolute seconds). */
  range: ClipRange | null;
  /** Clips: start again at the clip's start when it ends. */
  loopClip: boolean;
  /** YouTube error: the video can't play here (private, removed, embedding off). */
  unavailable: boolean;
  mask: ChromeMask;
}

export interface ClipRange {
  start: number;
  end: number;
}

export interface SessionHooks {
  /** Where the learner is, every 10 s while playing and on pause / end / close. */
  onProgress?(t: number, duration: number): void;
  /** Seconds actually watched since the last call (for the daily goal and streak). */
  onWatched?(seconds: number): void;
  onEnded?(): void;
}

export interface SessionOptions {
  videoId: string;
  cues: readonly Cue[];
  /** Length from the catalog: shown before YouTube reports it, and used to spot ads. */
  duration: number;
  startAt?: number;
  rate?: number;
  autoPause?: boolean;
  /** Clips: play only this part of the video; `startAt` defaults to its start. */
  clip?: ClipRange;
  hooks?: SessionHooks;
  /** Clock and timers (tests). */
  now?: () => number;
}

const TICK_MS = 100;
const SEEK_MASK_MS = 3500;
const FIRST_START_TOP_MS = 11_000;
const PROGRESS_EVERY_S = 10;

type Listener = () => void;

/**
 * One watch session over a YouTube IFrame player: position, the current sentence,
 * learning-mode rules (loop, auto-pause), sentence jumps, speed, the masks over
 * YouTube's own UI, ads, and progress reporting. Framework-free; the React player
 * subscribes to it. Port of PlayerSession (app/lib/features/player/player_session.dart).
 */
export class PlayerSession {
  readonly videoId: string;
  readonly cues: readonly Cue[];
  private readonly rules = new SentenceRules();
  private readonly hooks: SessionHooks;
  private readonly now: () => number;
  private readonly catalogDuration: number;
  private player: YtPlayer | null = null;
  private listeners = new Set<Listener>();
  private snap: PlayerSnapshot;
  private tick: ReturnType<typeof setInterval> | null = null;
  private seekMaskUntil = 0;
  private firstTopUntil = 0;
  private maskTimer: ReturnType<typeof setTimeout> | null = null;
  private reported = { t: 0, at: 0 };
  private lastTickPos = -1;
  private watchedPending = 0;
  private lastProgressAt = -Infinity;
  private resumeAt: number;
  private wasPlayingBeforeLookup = false;
  private disposed = false;
  private readonly range: ClipRange | null;
  /** The clip played to its end (it stays "ended" until the next seek). */
  private clipDone = false;

  constructor(o: SessionOptions) {
    this.videoId = o.videoId;
    this.cues = o.cues;
    this.hooks = o.hooks ?? {};
    this.now = o.now ?? (() => Date.now());
    this.catalogDuration = o.duration;
    this.range = o.clip ?? null;
    const r = this.range;
    this.resumeAt = r ? Math.min(Math.max(o.startAt ?? r.start, r.start), r.end) : (o.startAt ?? 0);
    this.rules.autoPause = o.autoPause ?? false;
    const position = this.resumeAt;
    this.snap = {
      ready: false,
      yt: 'unstarted',
      started: false,
      playing: false,
      ended: false,
      position,
      duration: o.duration,
      index: cueIndexAt(o.cues, position),
      rate: o.rate ?? 1,
      muted: false,
      loop: false,
      autoPause: this.rules.autoPause,
      ad: false,
      range: this.range,
      loopClip: false,
      unavailable: false,
      mask: chromeMaskFor({ state: 'unstarted', started: false, recentlySeeked: false, firstStartTop: false }),
    };
  }

  // Subscription ---------------------------------------------------------------

  get = (): PlayerSnapshot => this.snap;

  subscribe = (l: Listener): (() => void) => {
    this.listeners.add(l);
    return () => this.listeners.delete(l);
  };

  private set(patch: Partial<PlayerSnapshot>) {
    const next = { ...this.snap, ...patch };
    next.mask = chromeMaskFor({
      state: next.yt,
      started: next.started,
      recentlySeeked: this.now() < this.seekMaskUntil,
      firstStartTop: this.now() < this.firstTopUntil,
      ad: next.ad,
    });
    const changed = (Object.keys(next) as (keyof PlayerSnapshot)[]).some((k) =>
      k === 'mask' ? JSON.stringify(next.mask) !== JSON.stringify(this.snap.mask) : next[k] !== this.snap[k],
    );
    if (!changed) return;
    this.snap = next;
    for (const l of [...this.listeners]) l();
  }

  // YouTube events -------------------------------------------------------------

  /** The YouTube player is ready (onReady). */
  attach(player: YtPlayer): void {
    this.player = player;
    if (this.snap.rate !== 1) player.setPlaybackRate(this.snap.rate);
    const d = player.getDuration();
    this.set({ ready: true, duration: d > 0 ? d : this.snap.duration });
  }

  /** onStateChange with YouTube's numeric state. */
  onState(code: number): void {
    const yt = STATES[code] ?? 'unknown';
    const playing = yt === 'playing';
    if (playing && !this.snap.playing) {
      // Extrapolation restarts from YouTube's own clock.
      if (this.player) this.reported = { t: this.player.getCurrentTime(), at: this.now() };
      this.markSeek(!this.snap.started);
      this.hideYoutubeCaptions();
      if (this.snap.rate !== 1) this.player?.setPlaybackRate(this.snap.rate);
      this.startTicking();
    }
    if (!playing && this.snap.playing) {
      this.stopTicking();
      this.sample();
      this.flushProgress();
    }
    const ended = yt === 'ended' || this.clipDone;
    if (ended && !this.snap.ended) this.hooks.onEnded?.();
    this.set({ yt, playing, ended, started: this.snap.started || playing });
    if (playing) this.sample();
  }

  /** onError: 2 / 5 bad request or HTML5 error, 100 removed or private, 101 / 150 embedding not allowed. */
  onError(code: number): void {
    if (code === 100 || code === 101 || code === 150 || code === 2 || code === 5) {
      this.stopTicking();
      this.set({ unavailable: true, playing: false });
    }
  }

  /** Where YouTube should start (the resume point), for the player's `start` param. */
  get startSeconds(): number {
    return Math.floor(this.resumeAt);
  }

  // Clock ------------------------------------------------------------------------

  private startTicking() {
    this.tick = setInterval(() => this.sample(), TICK_MS);
  }

  private stopTicking() {
    if (this.tick) clearInterval(this.tick);
    this.tick = null;
  }

  /**
   * Reads the position. YouTube only reports it a few times a second, so between two
   * reports it is extrapolated from the wall clock (smooth captions, exact auto-pause).
   */
  sample(): void {
    const p = this.player;
    if (!p || this.disposed) return;
    const t0 = p.getCurrentTime();
    const now = this.now();
    if (t0 !== this.reported.t) this.reported = { t: t0, at: now };
    const t = this.snap.playing ? this.reported.t + ((now - this.reported.at) / 1000) * this.snap.rate : t0;

    if (this.snap.playing && this.lastTickPos >= 0) {
      const dt = t - this.lastTickPos;
      if (dt > 0 && dt < 2) this.watchedPending += dt / this.snap.rate;
    }
    this.lastTickPos = t;

    const d = p.getDuration();
    const vid = p.getVideoData?.()?.video_id;
    const ad = this.snap.playing && ((!!vid && vid !== this.videoId) || (this.catalogDuration > 0 && d > 0 && Math.abs(d - this.catalogDuration) > 5));

    let index = cueIndexAt(this.cues, t);
    const r = this.range;
    const dur = d > 0 ? d : this.snap.duration;
    if (!ad && r && this.snap.playing && !this.clipDone && t >= r.end) {
      // End of the clip: again from its start, or stop there like the end of a video.
      if (this.snap.loopClip) {
        this.rules.resetAfterSeek();
        this.seekPlayer(r.start);
        this.set({ position: r.start, index: cueIndexAt(this.cues, r.start), ad, duration: dur });
        return;
      }
      this.clipDone = true;
      p.pauseVideo();
      this.hooks.onEnded?.();
      this.set({ position: r.end, index, ad, ended: true, duration: dur });
      return;
    }
    if (!ad) {
      const action = this.rules.onPosition(this.cues, t, this.snap.playing);
      if (action.kind === 'pause' || action.kind === 'pauseAndSeek') p.pauseVideo();
      if (action.kind === 'seek' || action.kind === 'pauseAndSeek') {
        this.seekPlayer(action.to);
        index = cueIndexAt(this.cues, action.to);
      }
    }
    this.set({ position: t, index, ad, duration: !ad && d > 0 ? d : this.snap.duration });
    if (this.snap.playing && this.now() - this.lastProgressAt >= PROGRESS_EVERY_S * 1000) this.flushProgress();
  }

  /** Reports watched time and the position (every 10 s while playing, on pause, end and close). */
  private flushProgress() {
    if (this.snap.ad) return;
    if (this.watchedPending > 0) {
      this.hooks.onWatched?.(this.watchedPending);
      this.watchedPending = 0;
    }
    this.lastProgressAt = this.now();
    this.hooks.onProgress?.(this.snap.position, this.snap.duration);
  }

  // Masks --------------------------------------------------------------------------

  /** After every start, resume and seek YouTube flashes its title bar and "More videos". */
  private markSeek(firstStart = false) {
    const now = this.now();
    this.seekMaskUntil = now + SEEK_MASK_MS;
    if (firstStart) this.firstTopUntil = now + FIRST_START_TOP_MS;
    if (this.maskTimer) clearTimeout(this.maskTimer);
    const until = Math.max(this.seekMaskUntil, this.firstTopUntil);
    const refresh = (at: number) => {
      this.maskTimer = setTimeout(
        () => {
          this.set({});
          if (this.now() < until) refresh(until);
        },
        Math.max(0, at - this.now()) + 20,
      );
    };
    refresh(this.seekMaskUntil);
    this.set({});
  }

  /** Our bilingual captions replace YouTube's; some videos turn the creator's captions on anyway. */
  private hideYoutubeCaptions() {
    const run = () => {
      if (this.disposed) return;
      try {
        this.player?.unloadModule?.('captions');
        this.player?.unloadModule?.('cc');
      } catch {
        // Older players without modules.
      }
    };
    run();
    setTimeout(run, 1500);
    setTimeout(run, 4000);
  }

  // Controls -----------------------------------------------------------------------

  togglePlay(): void {
    if (!this.player || this.snap.unavailable) return;
    if (this.snap.playing) this.player.pauseVideo();
    else {
      if (this.snap.ended) this.seekTo(0);
      this.player.playVideo();
    }
  }

  play(): void {
    if (this.player && !this.snap.playing && !this.snap.unavailable) this.player.playVideo();
  }

  pause(): void {
    if (this.player && this.snap.playing) this.player.pauseVideo();
  }

  private seekPlayer(t: number) {
    this.markSeek();
    this.reported = { t, at: this.now() };
    this.lastTickPos = -1;
    this.player?.seekTo(t, true);
  }

  seekTo(t: number): void {
    const r = this.range;
    const max = r ? r.end - 0.5 : this.snap.duration > 0 ? this.snap.duration - 0.5 : t;
    const to = Math.max(r?.start ?? 0, Math.min(t, max));
    this.clipDone = false;
    this.rules.resetAfterSeek();
    const index = cueIndexAt(this.cues, to);
    this.rules.anchor(index);
    this.seekPlayer(to);
    this.set({ position: to, index, ended: false });
  }

  seekBy(delta: number): void {
    this.seekTo(this.snap.position + delta);
  }

  /** Previous sentence; restarts the current one when more than 1.5 s into it. */
  prev(): void {
    if (this.cues.length === 0) return this.seekBy(-5);
    const i = Math.max(0, this.snap.index);
    const target = this.snap.position - this.cues[i]!.s > 1.5 || i === 0 ? i : i - 1;
    this.seekTo(this.cues[target]!.s);
    this.play();
  }

  next(): void {
    if (this.cues.length === 0) return this.seekBy(5);
    const i = this.snap.index + 1;
    if (i >= this.cues.length) return;
    this.seekTo(this.cues[i]!.s);
    this.play();
  }

  /** Plays sentence `i` (transcript click, "Also at 0:07"). */
  playSentence(i: number): void {
    const c = this.cues[i];
    if (!c) return;
    this.seekTo(c.s);
    this.play();
  }

  setRate(rate: number): void {
    this.player?.setPlaybackRate(rate);
    this.set({ rate });
  }

  setLoop(loop: boolean): void {
    this.rules.loop = loop;
    this.rules.anchor(this.snap.index);
    this.set({ loop });
  }

  /** Clips: play the clip again and again. */
  setLoopClip(loopClip: boolean): void {
    this.set({ loopClip });
  }

  setAutoPause(autoPause: boolean): void {
    this.rules.autoPause = autoPause;
    this.set({ autoPause });
  }

  toggleMute(): void {
    if (!this.player) return;
    if (this.snap.muted) this.player.unMute();
    else this.player.mute();
    this.set({ muted: !this.snap.muted });
  }

  /** Pauses for a word lookup; endLookup resumes (a second early) only if it was playing. */
  beginLookup(): void {
    this.wasPlayingBeforeLookup = this.snap.playing;
    this.pause();
  }

  endLookup(): void {
    if (!this.wasPlayingBeforeLookup) return;
    this.wasPlayingBeforeLookup = false;
    this.seekPlayer(Math.max(0, this.snap.position - 1));
    this.play();
  }

  /** Saves where the learner is right now (the tab is being hidden or closed). */
  saveNow = (): void => {
    if (this.disposed) return;
    this.sample();
    this.flushProgress();
  };

  dispose(): void {
    if (this.disposed) return;
    this.sample();
    this.flushProgress();
    this.disposed = true;
    this.stopTicking();
    if (this.maskTimer) clearTimeout(this.maskTimer);
    this.listeners.clear();
    try {
      this.player?.destroy();
    } catch {
      // Already gone with its iframe.
    }
    this.player = null;
  }
}
