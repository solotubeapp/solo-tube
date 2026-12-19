/** CEFR bands in order, with the half steps the catalog uses ("B2+"). */
export const LEVELS = ['A1', 'A2', 'A2+', 'B1', 'B1+', 'B2', 'B2+', 'C1', 'C2'] as const;
export type Level = (typeof LEVELS)[number];

/** The levels a learner can pick (Settings, "Pick my level"). */
export const PICKABLE: readonly Level[] = ['A2', 'B1', 'B2', 'C1'];

export const DEFAULT_LEVEL: Level = 'B2';

export function parseLevel(v: unknown): Level | null {
  return typeof v === 'string' && (LEVELS as readonly string[]).includes(v.toUpperCase()) ? (v.toUpperCase() as Level) : null;
}

/**
 * How a video's level compares with the learner's: "Easy for you", "At your level",
 * "A little challenge", "A big challenge". Text only (design rule: no coloured dots).
 * Two half steps or more above is a big challenge; anything below is easy.
 */
export type Fit = 'easy' | 'fit' | 'stretch' | 'hard';

export function fitOf(videoCefr: string, user: Level): Fit {
  const v = LEVELS.indexOf((parseLevel(videoCefr) ?? user) as Level);
  const u = LEVELS.indexOf(user);
  if (v < u) return 'easy';
  if (v === u) return 'fit';
  return v - u === 1 ? 'stretch' : 'hard';
}
