import { FakeYtPlayer, installFakeYt } from '@/test/fake-yt';
import { SegmentAudio, SLOW_RATE } from './segment';

function setup(initial: string | null = 'a') {
  installFakeYt();
  const p = new FakeYtPlayer(document.createElement('div').appendChild(document.createElement('div')), { videoId: initial ?? '', playerVars: {}, events: {} });
  const a = new SegmentAudio(initial);
  const seen: boolean[] = [];
  a.subscribe(() => seen.push(a.get().playing));
  a.subscribe(() => {})();
  return { p, a, seen };
}

describe('SegmentAudio', () => {
  beforeEach(() => vi.useFakeTimers());
  afterEach(() => vi.useRealTimers());

  it('plays a sentence of the cued video from just before its start and stops just after its end', () => {
    const { p, a, seen } = setup();
    a.prepare({ videoId: 'a', start: 10, end: 12 });
    a.play(); // not ready yet: nothing
    expect(a.get().playing).toBe(false);
    a.attach(p);
    expect(a.get().ready).toBe(true);
    a.play();
    expect(p.calls).toEqual(['seek:9.85', 'play', 'rate:1']);
    expect(a.get().playing).toBe(true);
    p.t = 5; // the seek has not landed: not stopped
    vi.advanceTimersByTime(100);
    p.t = 13;
    vi.advanceTimersByTime(100);
    expect(a.get().playing).toBe(true);
    p.t = 11;
    vi.advanceTimersByTime(100);
    p.t = 12.4;
    vi.advanceTimersByTime(100);
    expect(a.get().playing).toBe(false);
    expect(p.calls.at(-1)).toBe('pause');
    a.sample(); // idle: nothing
    expect(seen).toEqual([false, true, false]);
  });

  it('loads another video when playing, cues it when preparing, and the speed follows', () => {
    const { p, a } = setup();
    a.attach(p);
    a.prepare({ videoId: 'b', start: 0.1, end: 2 });
    expect(p.calls).toEqual(['cue:b@0']);
    a.prepare({ videoId: 'b', start: 3, end: 4 });
    a.setSlow(true);
    expect(p.calls.at(-1)).toBe(`rate:${SLOW_RATE}`);
    a.play();
    a.onState(1);
    expect(p.calls.slice(-2)).toEqual([`rate:${SLOW_RATE}`, `rate:${SLOW_RATE}`]);
    // a sentence of a video that isn't in the player yet loads it
    a.stop();
    expect(p.calls.at(-1)).toBe('pause');
    a.stop(); // already stopped: no second pause
    expect(p.calls.filter((c) => c === 'pause')).toHaveLength(1);
    const b = new SegmentAudio(null);
    b.prepare({ videoId: 'c', start: 1, end: 2 });
    const q = new FakeYtPlayer(document.createElement('div').appendChild(document.createElement('div')), { videoId: 'x', playerVars: {}, events: {} });
    b.attach(q); // cued on attach
    expect(q.calls).toEqual(['cue:c@0.85']);
  });

  it('YouTube pausing or ending the sentence stops it; the pause before the seek does not', () => {
    const { p, a } = setup();
    a.attach(p);
    a.prepare({ videoId: 'a', start: 10, end: 12 });
    a.play();
    a.onState(2);
    expect(a.get().playing).toBe(true);
    p.t = 10;
    a.sample();
    a.onState(0);
    expect(a.get().playing).toBe(false);
    a.onState(1); // not wanted any more: no rate change
    expect(p.calls.filter((c) => c.startsWith('rate'))).toHaveLength(1);
  });

  it('preparing the next sentence stops the one playing', () => {
    const { p, a } = setup();
    a.attach(p);
    a.prepare({ videoId: 'a', start: 10, end: 12 });
    a.play();
    a.prepare({ videoId: 'a', start: 20, end: 22 });
    expect(a.get().playing).toBe(false);
    expect(p.calls.at(-1)).toBe('pause');
  });

  it('an error marks the video failed until another video is prepared', () => {
    const { p, a } = setup();
    a.attach(p);
    a.prepare({ videoId: 'a', start: 1, end: 2 });
    a.play();
    a.onError();
    expect(a.get()).toMatchObject({ failed: true, playing: false });
    a.play();
    expect(a.get().playing).toBe(false);
    a.prepare({ videoId: 'b', start: 1, end: 2 });
    expect(a.get().failed).toBe(false);
  });

  it('dispose destroys the player and ignores later calls', () => {
    const { p, a } = setup();
    a.attach(p);
    a.prepare({ videoId: 'a', start: 1, end: 2 });
    a.dispose();
    expect(p.destroyed).toBe(true);
    a.play();
    a.setSlow(true);
    a.stop();
    const b = new SegmentAudio();
    b.attach({
      ...p,
      destroy: () => {
        throw new Error('gone');
      },
    } as never);
    expect(() => b.dispose()).not.toThrow();
    const c = new SegmentAudio();
    c.dispose();
    c.prepare({ videoId: 'a', start: 1, end: 2 });
    c.play();
  });
});
