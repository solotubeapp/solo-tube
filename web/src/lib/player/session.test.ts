import { PlayerSession, type YtPlayer } from './session';

const cues = [
  { i: 1, s: 1, e: 3, en: 'one', vi: 'một' },
  { i: 2, s: 3, e: 5, en: 'two', vi: 'hai' },
  { i: 3, s: 6, e: 8, en: 'three', vi: 'ba' },
];

class FakeYt implements YtPlayer {
  t = 0;
  d = 100;
  vid: string | undefined = 'vid00000001';
  calls: string[] = [];
  playVideo = vi.fn(() => void this.calls.push('play'));
  pauseVideo = vi.fn(() => void this.calls.push('pause'));
  seekTo = vi.fn((s: number) => {
    this.t = s;
    this.calls.push(`seek:${s}`);
  });
  getCurrentTime = () => this.t;
  getDuration = () => this.d;
  setPlaybackRate = vi.fn();
  mute = vi.fn();
  unMute = vi.fn();
  unloadModule = vi.fn();
  getVideoData = () => ({ video_id: this.vid });
  destroy = vi.fn();
}

let now = 0;
const clock = () => now;

function make(opts: Partial<ConstructorParameters<typeof PlayerSession>[0]> = {}) {
  const yt = new FakeYt();
  const hooks = { onProgress: vi.fn(), onWatched: vi.fn(), onEnded: vi.fn() };
  const s = new PlayerSession({ videoId: 'vid00000001', cues, duration: 100, now: clock, hooks, ...opts });
  return { s, yt, hooks };
}

beforeEach(() => {
  vi.useFakeTimers();
  now = 1_000_000;
});
afterEach(() => vi.useRealTimers());

const advance = (ms: number) => {
  now += ms;
  vi.advanceTimersByTime(ms);
};

describe('PlayerSession', () => {
  it('starts covered by the thumbnail, at the resume point', () => {
    const { s } = make({ startAt: 3.5, rate: 0.75, autoPause: true });
    expect(s.get()).toMatchObject({ ready: false, position: 3.5, index: 1, rate: 0.75, autoPause: true, mask: { thumbnail: true } });
    expect(s.startSeconds).toBe(3);
  });

  it('attaches, plays, ticks and reports progress, never covering the playing video', () => {
    const { s, yt, hooks } = make({ rate: 1.25 });
    const seen = vi.fn();
    const off = s.subscribe(seen);
    s.attach(yt);
    expect(yt.setPlaybackRate).toHaveBeenCalledWith(1.25);
    expect(s.get()).toMatchObject({ ready: true, duration: 100 });
    s.onState(1);
    expect(s.get()).toMatchObject({ playing: true, started: true, yt: 'playing', mask: { thumbnail: false, dim: false } });
    expect(yt.unloadModule).toHaveBeenCalledWith('captions');
    // Position extrapolated between YouTube's reports.
    yt.t = 1.2;
    advance(100);
    expect(s.get().index).toBe(0);
    advance(500);
    expect(s.get().position).toBeCloseTo(1.2 + 0.5 * 1.25, 1);
    yt.t = 4;
    advance(12000);
    expect(s.get().mask).toEqual({ thumbnail: false, dim: false });
    expect(hooks.onProgress).toHaveBeenCalled();
    expect(hooks.onWatched).toHaveBeenCalled();
    s.onState(2);
    expect(s.get()).toMatchObject({ playing: false, mask: { thumbnail: false, dim: true } });
    s.onState(0);
    expect(hooks.onEnded).toHaveBeenCalledTimes(1);
    s.onState(0);
    expect(hooks.onEnded).toHaveBeenCalledTimes(1);
    expect(s.get().mask.thumbnail).toBe(true);
    s.onState(42);
    expect(s.get().yt).toBe('unknown');
    off();
    expect(seen).toHaveBeenCalled();
  });

  it('covers the last 20 seconds of a long video, where YouTube shows its end-screen cards', () => {
    const { s, yt } = make();
    s.attach(yt);
    s.onState(1);
    yt.t = 79;
    s.sample();
    expect(s.get().mask.thumbnail).toBe(false);
    yt.t = 80;
    s.sample();
    expect(s.get().mask.thumbnail).toBe(true);
  });

  it('never covers the end of a short video', () => {
    const { s, yt } = make({ duration: 60 });
    yt.d = 60;
    s.attach(yt);
    s.onState(1);
    yt.t = 55;
    s.sample();
    expect(s.get().mask.thumbnail).toBe(false);
  });

  it('handles events before the player is ready, and reads the clock while paused', () => {
    const { s, yt } = make();
    s.onState(1);
    s.onState(2);
    s.attach(yt);
    yt.t = 4;
    s.sample();
    expect(s.get()).toMatchObject({ position: 4, index: 1 });
  });

  it('keeps the catalog duration until YouTube knows it', () => {
    const { s, yt } = make();
    yt.d = 0;
    s.attach(yt);
    expect(s.get().duration).toBe(100);
  });

  it('hands a load error (2 / 5) to its owner, else shows it as a load error', () => {
    const owner = make({ hooks: { onLoadError: () => true } });
    owner.s.attach(owner.yt);
    owner.s.onError(5);
    expect(owner.s.get()).toMatchObject({ unavailable: false, loadError: false });
    const { s, yt } = make();
    s.attach(yt);
    s.onError(2);
    expect(s.get()).toMatchObject({ unavailable: true, loadError: true });
  });

  it('marks unavailable videos', () => {
    const { s, yt } = make();
    s.attach(yt);
    s.onError(1);
    expect(s.get().unavailable).toBe(false);
    s.onError(150);
    expect(s.get().unavailable).toBe(true);
    s.togglePlay();
    s.play();
    expect(yt.playVideo).not.toHaveBeenCalled();
  });

  it('loops a sentence and auto-pauses', () => {
    const { s, yt } = make();
    s.attach(yt);
    s.onState(1);
    yt.t = 1.5;
    advance(100);
    s.setLoop(true);
    yt.t = 2.98;
    advance(100);
    expect(yt.calls).toContain('seek:1');
    expect(s.get().loop).toBe(true);
    s.setLoop(false);
    s.setAutoPause(true);
    yt.t = 4.95;
    advance(100);
    expect(yt.pauseVideo).toHaveBeenCalled();
    expect(s.get().autoPause).toBe(true);
    // Auto-pause catching a jump past a line's end also seeks back to it.
    yt.t = 5.5;
    advance(100);
    yt.t = 6.5;
    advance(100);
    yt.t = 9.5;
    advance(100);
    const fresh = make();
    fresh.s.attach(fresh.yt);
    fresh.s.setAutoPause(true);
    fresh.s.onState(1);
    fresh.yt.t = 1.5;
    advance(100);
    fresh.yt.t = 3.5;
    advance(100);
    expect(fresh.yt.calls.slice(-2)).toEqual(['pause', 'seek:2.95']);
  });

  it('spots an ad and suspends the rules and progress', () => {
    const { s, yt, hooks } = make();
    s.attach(yt);
    s.setAutoPause(true);
    s.onState(1);
    yt.vid = 'otherVideo1';
    yt.d = 15;
    yt.t = 2.97;
    advance(100);
    expect(s.get().ad).toBe(true);
    expect(s.get().mask).toEqual({ thumbnail: false, dim: false });
    expect(s.get().duration).toBe(100);
    expect(yt.pauseVideo).not.toHaveBeenCalled();
    hooks.onProgress.mockClear();
    s.onState(2);
    expect(hooks.onProgress).not.toHaveBeenCalled();
    // A duration far from the catalog's is an ad too.
    yt.vid = undefined;
    s.onState(1);
    advance(100);
    expect(s.get().ad).toBe(true);
  });

  it('jumps between sentences', () => {
    const { s, yt } = make();
    s.attach(yt);
    s.seekTo(3.2);
    expect(s.get()).toMatchObject({ index: 1, position: 3.2 });
    s.prev(); // within 1.5 s of the start -> previous line
    expect(yt.calls).toContain('seek:1');
    expect(yt.playVideo).toHaveBeenCalled();
    s.seekTo(4.8);
    s.prev(); // more than 1.5 s in -> restart the line
    expect(yt.calls.at(-2)).toBe('seek:3');
    s.seekTo(0.2);
    s.prev(); // before the first line
    expect(yt.calls.at(-2)).toBe('seek:1');
    s.next();
    expect(s.get().index).toBe(1);
    s.seekTo(7);
    yt.calls.length = 0;
    s.next(); // last line: nothing
    expect(yt.calls).toEqual([]);
    s.playSentence(0);
    expect(yt.calls).toEqual(['seek:1', 'play']);
    s.playSentence(9);
    expect(yt.calls).toEqual(['seek:1', 'play']);
    s.seekTo(500);
    expect(s.get().position).toBe(99.5);
    s.seekBy(-200);
    expect(s.get().position).toBe(0);
  });

  it('without subtitles, prev / next skip 5 s', () => {
    const { s, yt } = make({ cues: [] });
    s.attach(yt);
    s.seekTo(20);
    s.prev();
    expect(s.get().position).toBe(15);
    s.next();
    expect(s.get().position).toBe(20);
  });

  it('seeks without a duration', () => {
    const { s } = make({ duration: 0 });
    s.seekTo(42);
    expect(s.get().position).toBe(42);
  });

  it('plays, pauses, restarts at the end, mutes and changes speed', () => {
    const { s, yt } = make();
    s.togglePlay();
    s.toggleMute();
    expect(yt.playVideo).not.toHaveBeenCalled();
    s.attach(yt);
    s.togglePlay();
    expect(yt.playVideo).toHaveBeenCalledTimes(1);
    s.onState(1);
    s.togglePlay();
    expect(yt.pauseVideo).toHaveBeenCalledTimes(1);
    s.onState(0);
    s.togglePlay();
    expect(yt.calls.slice(-2)).toEqual(['seek:0', 'play']);
    s.toggleMute();
    expect(yt.mute).toHaveBeenCalled();
    expect(s.get().muted).toBe(true);
    s.toggleMute();
    expect(yt.unMute).toHaveBeenCalled();
    s.setRate(0.5);
    expect(yt.setPlaybackRate).toHaveBeenLastCalledWith(0.5);
    s.onState(2);
    s.onState(1);
    expect(yt.setPlaybackRate).toHaveBeenLastCalledWith(0.5);
    s.pause();
    s.play();
  });

  it('pauses for a lookup and resumes a second early', () => {
    const { s, yt } = make();
    s.endLookup();
    s.attach(yt);
    s.beginLookup();
    s.endLookup();
    expect(yt.playVideo).not.toHaveBeenCalled();
    s.onState(1);
    yt.t = 10;
    advance(100);
    s.beginLookup();
    expect(yt.pauseVideo).toHaveBeenCalled();
    s.onState(2);
    s.endLookup();
    expect(yt.calls.slice(-2)).toEqual([expect.stringMatching(/^seek:9/), 'play']);
  });

  it('survives players without modules, with failing modules, and a failing destroy', () => {
    const { s, yt } = make();
    yt.unloadModule = vi.fn(() => {
      throw new Error('no');
    });
    yt.destroy = vi.fn(() => {
      throw new Error('gone');
    });
    s.attach(yt);
    s.onState(1);
    s.dispose();
    advance(5000);
    s.dispose();
    s.sample();
    const plain = make();
    const { unloadModule: _u, getVideoData: _g, ...bare } = plain.yt;
    void _u;
    void _g;
    plain.s.attach(bare as YtPlayer);
    plain.s.onState(1);
    advance(100);
    expect(plain.s.get().ad).toBe(false);
  });

  it('saves the position on demand (tab hidden or closed), not after close', () => {
    const { s, yt, hooks } = make();
    s.attach(yt);
    s.onState(1);
    yt.t = 7;
    advance(1000);
    const save = s.saveNow;
    save();
    expect(hooks.onProgress).toHaveBeenLastCalledWith(7, 100);
    s.dispose();
    hooks.onProgress.mockClear();
    save();
    expect(hooks.onProgress).not.toHaveBeenCalled();
  });

  it('flushes progress and watched time on close', () => {
    const { s, yt, hooks } = make();
    s.attach(yt);
    s.onState(1);
    yt.t = 20;
    advance(100);
    yt.t = 21;
    advance(1000);
    s.dispose();
    expect(hooks.onProgress).toHaveBeenLastCalledWith(expect.any(Number), 100);
    const plain = new PlayerSession({ videoId: 'x', cues, duration: 0 });
    plain.dispose();
    expect(plain.get().ready).toBe(false);
  });

  describe('clip range', () => {
    const clip = { start: 3, end: 8 };

    it('starts at the clip, clamps the resume point and seeks inside it', () => {
      expect(make({ clip }).s.get()).toMatchObject({ position: 3, range: clip, loopClip: false });
      expect(make({ clip, startAt: 1 }).s.startSeconds).toBe(3);
      expect(make({ clip, startAt: 99 }).s.get().position).toBe(8);
      expect(make({ clip, startAt: 5 }).s.get().position).toBe(5);
      const { s, yt } = make({ clip });
      s.attach(yt);
      s.seekTo(0);
      expect(s.get().position).toBe(3);
      s.seekTo(50);
      expect(s.get().position).toBe(7.5);
    });

    it('stops at the end of the clip like the end of a video, and replays from its start', () => {
      const { s, yt, hooks } = make({ clip });
      s.attach(yt);
      yt.t = 3;
      s.onState(1);
      yt.t = 8.1;
      advance(100);
      expect(yt.pauseVideo).toHaveBeenCalled();
      expect(hooks.onEnded).toHaveBeenCalledTimes(1);
      expect(s.get()).toMatchObject({ ended: true, position: 8 });
      s.onState(2);
      expect(s.get()).toMatchObject({ ended: true, playing: false });
      expect(hooks.onEnded).toHaveBeenCalledTimes(1);
      s.togglePlay();
      expect(yt.seekTo).toHaveBeenLastCalledWith(3, true);
      expect(yt.playVideo).toHaveBeenCalled();
      expect(s.get().ended).toBe(false);
    });

    it('loops the clip when asked', () => {
      const { s, yt, hooks } = make({ clip });
      s.attach(yt);
      s.setLoopClip(true);
      expect(s.get().loopClip).toBe(true);
      yt.t = 7;
      s.onState(1);
      yt.d = 0;
      yt.t = 8.2;
      advance(100);
      expect(yt.seekTo).toHaveBeenLastCalledWith(3, true);
      expect(s.get()).toMatchObject({ position: 3, ended: false, index: 1, duration: 100 });
      expect(hooks.onEnded).not.toHaveBeenCalled();
    });

    it('keeps the clip end out of ads', () => {
      const { s, yt } = make({ clip });
      s.attach(yt);
      s.onState(1);
      yt.vid = 'adadadadada';
      yt.d = 0;
      yt.t = 30;
      advance(100);
      expect(s.get()).toMatchObject({ ad: true, ended: false });
    });

    it('stops at the end when YouTube reports no duration', () => {
      const { s, yt } = make({ clip });
      s.attach(yt);
      s.onState(1);
      yt.d = 0;
      yt.t = 9;
      advance(100);
      expect(s.get()).toMatchObject({ ended: true, duration: 100 });
    });
  });
});
