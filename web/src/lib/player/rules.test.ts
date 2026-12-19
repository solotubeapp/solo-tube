import { chromeMaskFor, cropFrame, clock, cueIndexAt, SentenceRules, speedLabel, stamp, stepSpeed } from './rules';

const cues = [
  { s: 1, e: 3 },
  { s: 3, e: 5 },
  { s: 6, e: 8 },
];

describe('cueIndexAt', () => {
  it('finds the line playing, keeps the previous one in gaps', () => {
    expect(cueIndexAt([], 2)).toBe(-1);
    expect(cueIndexAt(cues, 0.5)).toBe(-1);
    expect(cueIndexAt(cues, 1)).toBe(0);
    expect(cueIndexAt(cues, 4.9)).toBe(1);
    expect(cueIndexAt(cues, 5.5)).toBe(1);
    expect(cueIndexAt(cues, 99)).toBe(2);
  });
});

describe('SentenceRules', () => {
  it('does nothing when off, paused or before the first line', () => {
    const r = new SentenceRules();
    expect(r.onPosition(cues, 2, true)).toEqual({ kind: 'none' });
    expect(r.onPosition(cues, 2.99, false)).toEqual({ kind: 'none' });
    expect(r.onPosition(cues, 0.2, true)).toEqual({ kind: 'none' });
  });

  it('loops the anchored sentence', () => {
    const r = new SentenceRules();
    r.loop = true;
    r.anchor(0);
    expect(r.onPosition(cues, 2, true)).toEqual({ kind: 'none' });
    expect(r.onPosition(cues, 2.96, true)).toEqual({ kind: 'seek', to: 1 });
    expect(r.onPosition(cues, 3.2, true)).toEqual({ kind: 'seek', to: 1 });
  });

  it('loop with no anchor yet anchors on the first tick', () => {
    const r = new SentenceRules();
    r.loop = true;
    expect(r.onPosition(cues, 3.5, true)).toEqual({ kind: 'none' });
    expect(r.onPosition(cues, 4.99, true)).toEqual({ kind: 'seek', to: 3 });
    r.anchor(99);
    expect(r.onPosition(cues, 2, true)).toEqual({ kind: 'none' });
  });

  it('auto-pauses once at the end of each sentence', () => {
    const r = new SentenceRules();
    r.autoPause = true;
    expect(r.onPosition(cues, 2, true)).toEqual({ kind: 'none' });
    expect(r.onPosition(cues, 2.95, true)).toEqual({ kind: 'pause' });
    expect(r.onPosition(cues, 2.97, true)).toEqual({ kind: 'none' });
    expect(r.onPosition(cues, 3.5, true)).toEqual({ kind: 'none' });
  });

  it('auto-pause catches a line skipped between two ticks', () => {
    const r = new SentenceRules();
    r.autoPause = true;
    r.onPosition(cues, 4, true);
    expect(r.onPosition(cues, 6.5, true)).toEqual({ kind: 'pauseAndSeek', to: 4.95 });
  });

  it('resetAfterSeek forgets the last line and pause', () => {
    const r = new SentenceRules();
    r.autoPause = true;
    r.onPosition(cues, 2.95, true);
    r.resetAfterSeek();
    expect(r.onPosition(cues, 2.96, true)).toEqual({ kind: 'pause' });
  });
});

describe('chromeMaskFor', () => {
  const base = { state: 'playing' as const, started: true };
  it('never covers the video while it plays: a thumbnail before and after, a dim while paused', () => {
    expect(chromeMaskFor({ ...base, ad: true })).toEqual({ thumbnail: false, dim: false });
    expect(chromeMaskFor({ ...base, started: false }).thumbnail).toBe(true);
    expect(chromeMaskFor({ ...base, state: 'ended' }).thumbnail).toBe(true);
    expect(chromeMaskFor(base)).toEqual({ thumbnail: false, dim: false });
    expect(chromeMaskFor({ ...base, state: 'buffering' })).toEqual({ thumbnail: false, dim: false });
    expect(chromeMaskFor({ ...base, state: 'paused' })).toEqual({ thumbnail: false, dim: true });
    // YouTube's end-screen cards: covered in the last 20 s.
    expect(chromeMaskFor({ ...base, left: 21 })).toEqual({ thumbnail: false, dim: false });
    expect(chromeMaskFor({ ...base, left: 20 })).toEqual({ thumbnail: true, dim: false });
    expect(chromeMaskFor({ ...base, left: 5, ad: true })).toEqual({ thumbnail: false, dim: false });
  });
});

describe('cropFrame', () => {
  it('puts the whole 16:9 video on the box and YouTube UI outside it', () => {
    // 16:9 box: the iframe is as wide, taller by a quarter of the video each side.
    expect(cropFrame(1600, 900)).toEqual({ left: 0, top: -225, width: 1600, height: 1350 });
    // Phones: at least 64 px each side.
    expect(cropFrame(320, 180)).toEqual({ left: 0, top: -64, width: 320, height: 308 });
    // Wider than 16:9 (fullscreen on an ultrawide screen): only as wide as the video.
    expect(cropFrame(2560, 1080)).toEqual({ left: 320, top: -270, width: 1920, height: 1620 });
    // Taller than 16:9 (fullscreen on a 16:10 screen): the video sits in the middle.
    expect(cropFrame(1440, 900)).toEqual({ left: 0, top: 45 - 203, width: 1440, height: 810 + 406 });
    // Far taller than the video (fullscreen on an upright phone): still past both box edges.
    expect(cropFrame(412, 839)).toEqual({ left: 0, top: -64, width: 412, height: 967 });
  });
  it('fills the box during an ad or before it is measured', () => {
    expect(cropFrame(800, 450, true)).toEqual({ left: 0, top: 0, width: 800, height: 450 });
    expect(cropFrame(0, 0)).toEqual({ left: 0, top: 0, width: 0, height: 0 });
  });
});

describe('speed and clock', () => {
  it('steps through the speeds and clamps', () => {
    expect(stepSpeed(1, 1)).toBe(1.25);
    expect(stepSpeed(1, -1)).toBe(0.9);
    expect(stepSpeed(0.5, -1)).toBe(0.5);
    expect(stepSpeed(1.5, 1)).toBe(1.5);
    expect(stepSpeed(3, -1)).toBe(1.25);
    expect(speedLabel(0.75)).toBe('0.75x');
  });
  it('formats the clock and stamps', () => {
    expect(clock(26.9)).toBe('0:26');
    expect(clock(-3)).toBe('0:00');
    expect(clock(3723)).toBe('1:02:03');
    expect(stamp(25.96)).toBe('0:26');
  });
});
