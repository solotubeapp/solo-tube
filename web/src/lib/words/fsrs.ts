/**
 * FSRS-6 spaced repetition (Free Spaced Repetition Scheduler), the same scheduler as the
 * app (app/lib/models/fsrs.dart, ported from py-fsrs 6 with its 21 default parameters),
 * so a word reviewed on the web and on the phone is scheduled the same way. Times are
 * epoch milliseconds.
 */

export const LEARNING = 1;
export const REVIEW = 2;
export const RELEARNING = 3;
export type CardState = typeof LEARNING | typeof REVIEW | typeof RELEARNING;

/** The web uses two answers like the app: "Study again" = again, "Got it" = good. */
export const AGAIN = 1;
export const HARD = 2;
export const GOOD = 3;
export const EASY = 4;
export type Rating = typeof AGAIN | typeof HARD | typeof GOOD | typeof EASY;

export interface FsrsCard {
  state: CardState;
  step: number | null;
  stability: number | null;
  difficulty: number | null;
  due: number;
  lastReview: number | null;
  reps: number;
  lapses: number;
}

/** A card never reviewed: due right away. */
export const freshCard = (now: number): FsrsCard => ({
  state: LEARNING,
  step: 0,
  stability: null,
  difficulty: null,
  due: now,
  lastReview: null,
  reps: 0,
  lapses: 0,
});

export const DEFAULT_PARAMETERS: readonly number[] = [
  0.212, 1.2931, 2.3065, 8.2956, 6.4133, 0.8334, 3.0194, 0.001, 1.8722, 0.1666, 0.796, 1.4835, 0.0614, 0.2629, 1.6483, 0.6014, 1.8729, 0.5425, 0.0912, 0.0658,
  0.1542,
];

const MIN = 60_000;
const DAY = 86_400_000;
const STABILITY_MIN = 0.001;

export interface SchedulerOptions {
  parameters?: readonly number[];
  desiredRetention?: number;
  /** Learning and relearning steps in milliseconds. */
  learningSteps?: readonly number[];
  relearningSteps?: readonly number[];
  maximumInterval?: number;
  enableFuzzing?: boolean;
}

/** Python's round(): halves go to the even neighbour. */
export function roundHalfEven(x: number): number {
  const f = Math.floor(x);
  const diff = x - f;
  if (diff > 0.5) return f + 1;
  if (diff < 0.5) return f;
  return f % 2 === 0 ? f : f + 1;
}

/** Whole days, like Python's timedelta.days (floor). */
const days = (ms: number) => Math.floor(ms / DAY);
const clampD = (d: number) => Math.min(10, Math.max(1, d));
const clampS = (s: number) => Math.max(s, STABILITY_MIN);

const FUZZ_RANGES: readonly [number, number, number][] = [
  [2.5, 7, 0.15],
  [7, 20, 0.1],
  [20, Infinity, 0.05],
];

export class FsrsScheduler {
  private readonly w: readonly number[];
  private readonly retention: number;
  private readonly learningSteps: readonly number[];
  private readonly relearningSteps: readonly number[];
  private readonly maxInterval: number;
  private readonly fuzzing: boolean;
  private readonly decay: number;
  private readonly factor: number;

  constructor(o: SchedulerOptions = {}) {
    this.w = o.parameters ?? DEFAULT_PARAMETERS;
    this.retention = o.desiredRetention ?? 0.9;
    // The app's default: one 10-minute step, so a missed word comes back in the same session.
    this.learningSteps = o.learningSteps ?? [10 * MIN];
    this.relearningSteps = o.relearningSteps ?? [10 * MIN];
    this.maxInterval = o.maximumInterval ?? 36500;
    this.fuzzing = o.enableFuzzing ?? true;
    this.decay = -this.w[20]!;
    this.factor = Math.pow(0.9, 1 / this.decay) - 1;
  }

  /** Probability of recall at `now`. */
  retrievability(card: FsrsCard, now: number): number {
    if (card.lastReview === null || card.stability === null) return 0;
    const elapsed = Math.max(0, days(now - card.lastReview));
    return Math.pow(1 + (this.factor * elapsed) / card.stability, this.decay);
  }

  /** Applies `rating` at `now`. `fuzz` in [0, 1) picks the interval inside the fuzz range (random when left out). */
  review(input: FsrsCard, rating: Rating, now: number, fuzz?: number): FsrsCard {
    let card = input;
    if (card.state !== LEARNING && (card.stability === null || card.difficulty === null)) {
      // Damaged state: start over.
      card = { ...freshCard(card.due), reps: card.reps, lapses: card.lapses };
    }
    const daysSince = card.lastReview === null ? null : days(now - card.lastReview);
    let state: CardState = card.state;
    let step = card.step;
    let s: number;
    let d: number;
    let interval: number;
    let lapses = card.lapses;

    if (card.state === REVIEW) {
      const s0 = card.stability!;
      const d0 = card.difficulty!;
      s = daysSince !== null && daysSince < 1 ? this.shortTermStability(s0, rating) : this.nextStability(d0, s0, this.retrievability(card, now), rating);
      d = this.nextDifficulty(d0, rating);
      if (rating === AGAIN && this.relearningSteps.length > 0) {
        state = RELEARNING;
        step = 0;
        interval = this.relearningSteps[0]!;
        lapses += 1;
      } else {
        if (rating === AGAIN) lapses += 1;
        interval = this.nextInterval(s) * DAY;
      }
    } else {
      const steps = card.state === LEARNING ? this.learningSteps : this.relearningSteps;
      step ??= 0;
      if (card.stability === null || card.difficulty === null) {
        s = clampS(this.w[rating - 1]!);
        d = clampD(this.initialDifficulty(rating));
      } else if (daysSince !== null && daysSince < 1) {
        s = this.shortTermStability(card.stability, rating);
        d = this.nextDifficulty(card.difficulty, rating);
      } else {
        s = this.nextStability(card.difficulty, card.stability, this.retrievability(card, now), rating);
        d = this.nextDifficulty(card.difficulty, rating);
      }
      if (steps.length === 0 || (step >= steps.length && rating !== AGAIN) || rating === EASY || (rating === GOOD && step + 1 === steps.length)) {
        state = REVIEW;
        step = null;
        interval = this.nextInterval(s) * DAY;
      } else if (rating === AGAIN) {
        step = 0;
        interval = steps[0]!;
      } else if (rating === HARD) {
        interval = step === 0 && steps.length === 1 ? steps[0]! * 1.5 : step === 0 ? Math.floor((steps[0]! + steps[1]!) / 2) : steps[step]!;
      } else {
        step += 1;
        interval = steps[step]!;
      }
    }

    if (this.fuzzing && state === REVIEW) interval = this.fuzzed(interval, fuzz ?? Math.random());
    return { state, step, stability: s, difficulty: d, due: now + interval, lastReview: now, reps: card.reps + 1, lapses };
  }

  private initialDifficulty(r: Rating) {
    return this.w[4]! - Math.exp(this.w[5]! * (r - 1)) + 1;
  }

  private nextInterval(stability: number): number {
    const ivl = (stability / this.factor) * (Math.pow(this.retention, 1 / this.decay) - 1);
    return Math.min(this.maxInterval, Math.max(1, roundHalfEven(ivl)));
  }

  private shortTermStability(s: number, r: Rating) {
    let inc = Math.exp(this.w[17]! * (r - 3 + this.w[18]!)) * Math.pow(s, -this.w[19]!);
    if (r !== AGAIN) inc = Math.max(inc, 1);
    return clampS(s * inc);
  }

  private nextDifficulty(d: number, r: Rating) {
    const delta = -(this.w[6]! * (r - 3));
    const damped = d + ((10 - d) * delta) / 9;
    return clampD(this.w[7]! * this.initialDifficulty(EASY) + (1 - this.w[7]!) * damped);
  }

  private nextStability(d: number, s: number, r: number, rating: Rating) {
    const w = this.w;
    if (rating === AGAIN) {
      const longTerm = w[11]! * Math.pow(d, -w[12]!) * (Math.pow(s + 1, w[13]!) - 1) * Math.exp((1 - r) * w[14]!);
      return clampS(Math.min(longTerm, s / Math.exp(w[17]! * w[18]!)));
    }
    const hard = rating === HARD ? w[15]! : 1;
    const easy = rating === EASY ? w[16]! : 1;
    return clampS(s * (1 + Math.exp(w[8]!) * (11 - d) * Math.pow(s, -w[9]!) * (Math.exp((1 - r) * w[10]!) - 1) * hard * easy));
  }

  private fuzzed(interval: number, rnd: number): number {
    const n = days(interval);
    if (n < 2.5) return interval;
    let delta = 1;
    for (const [start, end, factor] of FUZZ_RANGES) delta += factor * Math.max(Math.min(n, end) - start, 0);
    const maxIvl = Math.min(roundHalfEven(n + delta), this.maxInterval);
    const minIvl = Math.min(Math.max(2, roundHalfEven(n - delta)), maxIvl);
    return Math.min(Math.floor(rnd * (maxIvl - minIvl + 1) + minIvl), this.maxInterval) * DAY;
  }
}

/** The web's scheduler: the app's settings. */
export const scheduler = new FsrsScheduler();

/** Memory strength 0-5 for the Words list's bars: from how long the word is remembered. */
export function memoryLevel(card: FsrsCard | undefined): number {
  if (!card || card.lastReview === null || card.stability === null) return 0;
  const s = card.stability;
  return s < 1 ? 1 : s < 4 ? 2 : s < 14 ? 3 : s < 45 ? 4 : 5;
}
