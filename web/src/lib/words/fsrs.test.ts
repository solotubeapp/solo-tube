import { AGAIN, EASY, freshCard, FsrsScheduler, GOOD, HARD, LEARNING, memoryLevel, RELEARNING, REVIEW, roundHalfEven, scheduler, type Rating } from './fsrs';

// Vectors from the reference implementation (py-fsrs 6, default parameters), the same
// ones app/test/fsrs_test.dart checks, so web and app schedule a word the same way.
const MIN = 60_000;
const DAY = 86_400_000;
const reference = (fuzz = false) => new FsrsScheduler({ learningSteps: [MIN, 10 * MIN], relearningSteps: [10 * MIN], enableFuzzing: fuzz });
const t0 = Date.UTC(2022, 10, 29, 12, 30);
const g = GOOD;
const a = AGAIN;

describe('FSRS-6', () => {
  it('matches py-fsrs test_review_card: intervals, stability, difficulty', () => {
    const s = reference();
    let card = freshCard(t0);
    let at = t0;
    const want: [number, number, number][] = [
      [LEARNING, 2.3065, 2.118104],
      [REVIEW, 2.3065, 2.111214],
      [REVIEW, 10.971048, 2.104331],
      [REVIEW, 46.316858, 2.097455],
      [REVIEW, 162.999816, 2.090586],
      [REVIEW, 497.876555, 2.083724],
      [RELEARNING, 6.890413, 7.383202],
      [RELEARNING, 2.154598, 9.125105],
      [REVIEW, 2.154598, 9.111208],
      [REVIEW, 3.983123, 9.097325],
      [REVIEW, 7.236254, 9.083456],
      [REVIEW, 12.483044, 9.069601],
      [REVIEW, 20.770357, 9.05576],
    ];
    const ratings: Rating[] = [g, g, g, g, g, g, a, a, g, g, g, g, g];
    const ivl: number[] = [];
    ratings.forEach((r, i) => {
      card = s.review(card, r, at);
      expect(card.state).toBe(want[i]![0]);
      expect(card.stability).toBeCloseTo(want[i]![1], 5);
      expect(card.difficulty).toBeCloseTo(want[i]![2], 5);
      ivl.push(Math.floor((card.due - card.lastReview!) / DAY));
      at = card.due;
    });
    expect(ivl).toEqual([0, 2, 11, 46, 163, 498, 0, 0, 2, 4, 7, 12, 21]);
    expect(card.reps).toBe(13);
    expect(card.lapses).toBe(1);
  });

  it('matches test_memo_state (fuzz does not change S/D)', () => {
    const s = reference(true);
    let card = freshCard(t0);
    let at = t0;
    const gaps = [0, 0, 1, 3, 8, 21];
    const ratings: Rating[] = [a, g, g, g, g, g];
    ratings.forEach((r, i) => {
      at += gaps[i]! * DAY;
      card = s.review(card, r, at);
    });
    expect(card.stability).toBeCloseTo(53.62691, 3);
    expect(card.difficulty).toBeCloseTo(6.3574867, 3);
  });

  it('matches late and same-day reviews', () => {
    const s = reference();
    let card = freshCard(t0);
    let at = t0;
    const gaps = [0, 30, 600, 2 * 86400, 10 * 86400, 3600];
    const ratings: Rating[] = [g, a, g, g, a, g];
    const want: [number, number, number, number][] = [
      [LEARNING, 2.3065, 2.118104, 600],
      [LEARNING, 0.775084, 7.394503, 60],
      [LEARNING, 0.828165, 7.382337, 600],
      [REVIEW, 3.754858, 7.370183, 345600],
      [RELEARNING, 0.89399, 9.120825, 600],
      [REVIEW, 0.946285, 9.106933, 86400],
    ];
    ratings.forEach((r, i) => {
      at += gaps[i]! * 1000;
      card = s.review(card, r, at);
      expect(card.state).toBe(want[i]![0]);
      expect(card.stability).toBeCloseTo(want[i]![1], 5);
      expect(card.difficulty).toBeCloseTo(want[i]![2], 5);
      expect((card.due - at) / 1000).toBe(want[i]![3]);
    });
  });

  it('handles Hard and Easy in learning, and the step limits', () => {
    const s = reference();
    const one = new FsrsScheduler({ enableFuzzing: false });
    expect(one.review(freshCard(t0), HARD, t0).due - t0).toBe(15 * MIN);
    expect(s.review(freshCard(t0), HARD, t0).due - t0).toBe(Math.floor((11 * MIN) / 2));
    const second = s.review(freshCard(t0), GOOD, t0);
    expect(second.step).toBe(1);
    expect(s.review(second, HARD, t0 + MIN).due - (t0 + MIN)).toBe(10 * MIN);
    expect(s.review(freshCard(t0), EASY, t0).state).toBe(REVIEW);
    // Past the last step anything but Again graduates; no steps at all graduates at once.
    expect(s.review({ ...second, step: 5 }, HARD, t0 + MIN).state).toBe(REVIEW);
    const none = new FsrsScheduler({ learningSteps: [], relearningSteps: [], enableFuzzing: false });
    const c = none.review(freshCard(t0), GOOD, t0);
    expect(c.state).toBe(REVIEW);
    // A review card failed without relearning steps stays in review with a lapse.
    const lapsed = none.review(c, AGAIN, c.due);
    expect(lapsed).toMatchObject({ state: REVIEW, lapses: 1 });
    // A relearning card reviewed days later uses long-term stability.
    const re = s.review({ ...lapsed, state: RELEARNING, step: null }, GOOD, lapsed.due + 3 * DAY);
    expect(re.state).toBe(REVIEW);
    // Hard and Easy on a review card scale the stability gain.
    const rv = s.review(s.review(freshCard(t0), GOOD, t0), GOOD, t0 + 2 * DAY);
    const gain = (r: Rating) => s.review(rv, r, rv.due).stability!;
    expect(gain(HARD)).toBeLessThan(gain(GOOD));
    expect(gain(EASY)).toBeGreaterThan(gain(GOOD));
    // A step that's lost counts as the first.
    expect(s.review({ ...freshCard(t0), step: null }, GOOD, t0).step).toBe(1);
  });

  it('drives difficulty to the minimum and never lets stability under it', () => {
    const s = reference();
    let card = freshCard(t0);
    for (let i = 0; i < 10; i++) card = s.review(card, EASY, t0 + i);
    expect(card.difficulty).toBe(1);
    card = freshCard(t0);
    for (let i = 0; i < 300; i++) {
      card = s.review(card, AGAIN, card.due + DAY);
      expect(card.stability).toBeGreaterThanOrEqual(0.001);
    }
  });

  it('has retrievability 0 for a new card and about 0.9 when due', () => {
    const s = reference();
    let card = freshCard(t0);
    expect(s.retrievability(card, t0)).toBe(0);
    card = s.review(card, g, t0);
    card = s.review(card, g, card.due);
    expect(s.retrievability(card, card.due)).toBeCloseTo(0.9, 1);
  });

  it('fuzzes inside the reference range, reproducibly', () => {
    const s = reference(true);
    let card = s.review(freshCard(t0), g, t0);
    card = s.review(card, g, card.due);
    const lo = (s.review(card, g, card.due, 0).due - card.due) / DAY;
    const hi = (s.review(card, g, card.due, 0.999).due - card.due) / DAY;
    expect(lo).toBeLessThan(11);
    expect(hi).toBeGreaterThan(11);
    expect(lo).toBeGreaterThanOrEqual(9);
    expect(hi).toBeLessThanOrEqual(13);
    expect(s.review(card, g, card.due, 0.5)).toEqual(s.review(card, g, card.due, 0.5));
    // Random when no fuzz is given; long intervals fuzz too.
    const far = s.review({ ...card, stability: 400 }, g, card.due + 300 * DAY);
    expect(far.state).toBe(REVIEW);
    expect(new FsrsScheduler({ maximumInterval: 3 }).review({ ...card, stability: 400 }, g, card.due).due - card.due).toBeLessThanOrEqual(3 * DAY);
  });

  describe('the app’s scheduler', () => {
    const s = new FsrsScheduler({ enableFuzzing: false });
    it('graduates Got it on a new word to 2 days', () => {
      const c = s.review(freshCard(t0), g, t0);
      expect(c.state).toBe(REVIEW);
      expect(c.due - t0).toBe(2 * DAY);
    });
    it('keeps Study again in learning for 10 minutes, then graduates', () => {
      let c = s.review(freshCard(t0), a, t0);
      expect(c).toMatchObject({ state: LEARNING, due: t0 + 10 * MIN });
      c = s.review(c, g, t0 + MIN);
      expect(c.state).toBe(REVIEW);
      expect(c.due).toBeGreaterThan(t0 + 20 * 3600_000);
    });
    it('relearns a forgotten card for 10 minutes with a lapse', () => {
      let c = s.review(freshCard(t0), g, t0);
      c = s.review(c, a, c.due);
      expect(c).toMatchObject({ state: RELEARNING, lapses: 1 });
      expect(c.due - c.lastReview!).toBe(10 * MIN);
    });
    it('starts a damaged card over', () => {
      const c = s.review({ ...freshCard(t0), state: REVIEW, step: null }, g, t0);
      expect(c.stability).toBeCloseTo(2.3065, 9);
    });
    it('is the default', () => {
      expect(scheduler.review(freshCard(t0), a, t0).due - t0).toBe(10 * MIN);
    });
  });

  it('rounds halves to even and turns stability into memory bars', () => {
    expect([0.5, 1.5, 2.4, 2.6].map(roundHalfEven)).toEqual([0, 2, 2, 3]);
    expect(memoryLevel(undefined)).toBe(0);
    expect(memoryLevel(freshCard(0))).toBe(0);
    const at = (stability: number) => memoryLevel({ ...freshCard(0), lastReview: 0, stability });
    expect([0.5, 2, 10, 30, 90].map(at)).toEqual([1, 2, 3, 4, 5]);
  });
});
