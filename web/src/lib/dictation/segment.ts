import type { YtPlayer } from '@/lib/player/session';

/** The YouTube player calls a segment player needs on top of the watch player's. */
export interface SegmentYt extends YtPlayer {
  cueVideoById(o: { videoId: string; startSeconds: number }): void;
}

export interface Segment {
  videoId: string;
  start: number;
  end: number;
}

export interface SegmentSnapshot {
  /** The YouTube player is ready. */
  ready: boolean;
  playing: boolean;
  /** The video can't be played here (removed, private, embedding off). */
  failed: boolean;
  slow: boolean;
}

/** Slow speed for "0.75x". */
export const SLOW_RATE = 0.75;
/** A little air around the sentence so the first and last sounds are not clipped. */
const LEAD = 0.15;
const TAIL = 0.35;
const TICK_MS = 100;

type Listener = () => void;

/**
 * Plays one sentence of a video: the sound of a dictation sentence is that stretch of
 * the YouTube video, played through one embedded player (hidden behind the dictation
 * card) from its start to its end, at normal or slow speed. The same player plays
 * every sentence, so after the first tap (the user gesture) the next sentence can
 * start by itself, also on iPhone. Port of YoutubeSegmentAudio
 * (app/lib/features/dictation/dictation_audio.dart).
 */
export class SegmentAudio {
  private player: SegmentYt | null = null;
  private item: Segment | null = null;
  /** The video in the player (the one it was created with, then the last cued or loaded). */
  private cued: string | null;
  private want = false;
  /** Playback reached the sentence since play(): ticks from before the seek landed must not stop it. */
  private inWindow = false;
  private tick: ReturnType<typeof setInterval> | null = null;
  private disposed = false;
  private listeners = new Set<Listener>();
  private snap: SegmentSnapshot = { ready: false, playing: false, failed: false, slow: false };

  constructor(initialVideo: string | null = null) {
    this.cued = initialVideo;
  }

  get = (): SegmentSnapshot => this.snap;

  subscribe = (l: Listener): (() => void) => {
    this.listeners.add(l);
    return () => this.listeners.delete(l);
  };

  private set(patch: Partial<SegmentSnapshot>) {
    const next = { ...this.snap, ...patch };
    if ((Object.keys(next) as (keyof SegmentSnapshot)[]).every((k) => next[k] === this.snap[k])) return;
    this.snap = next;
    for (const l of [...this.listeners]) l();
  }

  private get from() {
    return Math.max(0, this.item!.start - LEAD);
  }

  private get to() {
    return this.item!.end + TAIL;
  }

  private get rate() {
    return this.snap.slow ? SLOW_RATE : 1;
  }

  /** The YouTube player is ready (onReady). */
  attach(player: SegmentYt): void {
    this.player = player;
    this.set({ ready: true });
    if (this.item && this.cued !== this.item.videoId) this.prepare(this.item);
  }

  /** Gets the player ready for `item` (no sound yet). */
  prepare(item: Segment): void {
    this.item = item;
    this.want = false;
    this.inWindow = false;
    this.stopTicking();
    if (this.snap.playing) this.player?.pauseVideo();
    this.set({ playing: false });
    if (this.player && this.cued !== item.videoId) {
      this.cued = item.videoId;
      this.set({ failed: false });
      this.player.cueVideoById({ videoId: item.videoId, startSeconds: this.from });
    }
  }

  /** Plays the prepared sentence from its start. */
  play(): void {
    const p = this.player;
    if (!p || !this.item || this.disposed || this.snap.failed) return;
    this.want = true;
    this.inWindow = false;
    this.set({ playing: true }); // optimistic: the button shows "playing" at once
    // The sentence's video is always in the player by now (prepare / attach cue it).
    p.seekTo(this.from, true);
    p.playVideo();
    p.setPlaybackRate(this.rate);
    this.stopTicking();
    this.tick = setInterval(() => this.sample(), TICK_MS);
  }

  stop(): void {
    this.want = false;
    this.stopTicking();
    if (this.snap.playing) {
      this.set({ playing: false });
      this.player?.pauseVideo();
    }
  }

  setSlow(slow: boolean): void {
    this.set({ slow });
    this.player?.setPlaybackRate(this.rate);
  }

  /** Reads the position; stops at the end of the sentence. */
  sample(): void {
    const p = this.player;
    if (!p || !this.want || !this.item) return;
    const t = p.getCurrentTime();
    if (t >= this.from - 0.3 && t <= this.to) this.inWindow = true;
    if (this.inWindow && t >= this.to) {
      this.want = false;
      this.stopTicking();
      p.pauseVideo();
      this.set({ playing: false });
    }
  }

  /** onStateChange with YouTube's numeric state. */
  onState(code: number): void {
    // YouTube resets the speed when a video loads.
    if (code === 1 && this.want) this.player?.setPlaybackRate(this.rate);
    // Paused or ended by YouTube once the sentence was playing (not the pause left over from before the seek).
    if (this.snap.playing && this.inWindow && (code === 2 || code === 0)) {
      this.want = false;
      this.stopTicking();
      this.set({ playing: false });
    }
  }

  onError(): void {
    this.want = false;
    this.stopTicking();
    this.set({ failed: true, playing: false });
  }

  private stopTicking() {
    if (this.tick) clearInterval(this.tick);
    this.tick = null;
  }

  dispose(): void {
    this.disposed = true;
    this.stopTicking();
    this.listeners.clear();
    try {
      this.player?.destroy();
    } catch {
      // Already gone with its iframe.
    }
    this.player = null;
  }
}
