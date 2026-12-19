import { chromeBands, chromeMaskFor, clock, cueIndexAt, SentenceRules, speedLabel, stamp, stepSpeed } from './rules';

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
  const base = { state: 'playing' as const, started: true, recentlySeeked: false, firstStartTop: false };
  it('covers YouTube UI by state', () => {
    expect(chromeMaskFor({ ...base, ad: true })).toEqual({ thumbnail: false, top: false, bottom: false, dim: false });
    expect(chromeMaskFor({ ...base, started: false }).thumbnail).toBe(true);
    expect(chromeMaskFor({ ...base, state: 'ended' }).thumbnail).toBe(true);
    expect(chromeMaskFor({ ...base, recentlySeeked: true })).toMatchObject({ top: true, bottom: true, dim: false });
    expect(chromeMaskFor({ ...base, firstStartTop: true })).toMatchObject({ top: true, bottom: false });
    expect(chromeMaskFor(base)).toMatchObject({ top: false, bottom: false });
    expect(chromeMaskFor({ ...base, state: 'paused' })).toMatchObject({ top: true, bottom: true, dim: true });
    expect(chromeMaskFor({ ...base, state: 'buffering' })).toMatchObject({ top: true, bottom: true, dim: false });
  });
});

describe('chromeBands', () => {
  it('measured sizes plus margin, capped at half the box', () => {
    expect(chromeBands(0)).toEqual({ top: 0, bottom: 0 });
    expect(chromeBands(242)).toEqual({ top: 55, bottom: 63 });
    expect(chromeBands(484).top).toBeCloseTo(107);
    expect(chromeBands(60)).toEqual({ top: 30, bottom: 30 });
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
