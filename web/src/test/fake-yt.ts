import type { YtPlayer } from '@/lib/player/session';

type Events = { onReady?: (e: { target: YtPlayer }) => void; onStateChange?: (e: { data: number }) => void; onError?: (e: { data: number }) => void };

/** A YT.Player double: tests drive its clock and state by hand. */
export class FakeYtPlayer implements YtPlayer {
  static last: FakeYtPlayer | null = null;
  static all: FakeYtPlayer[] = [];
  t = 0;
  duration = 0;
  state = -1;
  videoId: string;
  vars: Record<string, string | number>;
  events: Events;
  calls: string[] = [];
  destroyed = false;

  constructor(el: HTMLElement, opts: { videoId: string; playerVars: Record<string, string | number>; events: Events }) {
    this.videoId = opts.videoId;
    this.vars = opts.playerVars;
    this.events = opts.events;
    const f = document.createElement('iframe');
    el.replaceWith(f);
    FakeYtPlayer.last = this;
    FakeYtPlayer.all.push(this);
  }

  ready() {
    this.events.onReady?.({ target: this });
  }
  emit(state: number) {
    this.state = state;
    this.events.onStateChange?.({ data: state });
  }
  error(code: number) {
    this.events.onError?.({ data: code });
  }
  playVideo() {
    this.calls.push('play');
  }
  pauseVideo() {
    this.calls.push('pause');
  }
  seekTo(s: number) {
    this.calls.push(`seek:${s}`);
    this.t = s;
  }
  getCurrentTime() {
    return this.t;
  }
  getDuration() {
    return this.duration;
  }
  setPlaybackRate(r: number) {
    this.calls.push(`rate:${r}`);
  }
  mute() {
    this.calls.push('mute');
  }
  unMute() {
    this.calls.push('unmute');
  }
  cueVideoById(o: { videoId: string; startSeconds: number }) {
    this.calls.push(`cue:${o.videoId}@${o.startSeconds}`);
    this.videoId = o.videoId;
    this.t = o.startSeconds;
  }
  unloadModule() {}
  getVideoData() {
    return { video_id: this.videoId };
  }
  destroy() {
    this.destroyed = true;
  }
}

export function installFakeYt() {
  FakeYtPlayer.last = null;
  FakeYtPlayer.all = [];
  window.YT = { Player: FakeYtPlayer as never };
  return () => {
    delete window.YT;
  };
}
