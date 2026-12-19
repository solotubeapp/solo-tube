/**
 * Dictation answer checking: tolerant word-by-word comparison of what the learner
 * typed with the sentence they heard. A port of the app's checker
 * (app/lib/features/dictation/checker.dart): both must judge an answer the same way.
 *
 * Both texts are normalised into comparable units first: case, punctuation and
 * curly quotes are ignored; contractions and their long forms match ("don't" =
 * "do not" = "dont"); numbers match in digits or words ("25" = "twenty-five");
 * hyphenated words match with spaces; a few spelling variants match ("colour" =
 * "color", "ok" = "okay"); fillers like "um" in the transcript are optional. Then
 * the units are aligned (edit distance over words), and a long word (5+ letters)
 * one typo away from the right one counts as right.
 */

/**
 * How one word of the result is shown: typed right; typed with a small typo (counts
 * as right; `text` is the right spelling); typed wrong (`typed` instead of `text`);
 * not typed; typed but not in the sentence (`typed`).
 */
export type WordMark = 'correct' | 'typo' | 'wrong' | 'missing' | 'extra';

/** One word (or a contraction / number group) of the checked answer, in sentence order. */
export interface DictationToken {
  mark: WordMark;
  /** The sentence's word(s), with their punctuation ('' for extra). */
  text: string;
  /** What the learner typed for it ('' for correct and missing words). */
  typed: string;
}

/** The checked answer. */
export interface DictationResult {
  tokens: DictationToken[];
  /** Sentence words the learner got right, out of `total`. */
  right: number;
  total: number;
  /** right / total (1 for an empty sentence). */
  score: number;
  /** Every word right and nothing extra. */
  perfect: boolean;
  /** The sentence words missed or got wrong, in order, without punctuation. */
  missedWords: string[];
}

const token = (mark: WordMark, text = '', typed = ''): DictationToken => ({ mark, text, typed });

export const isRight = (t: DictationToken) => t.mark === 'correct' || t.mark === 'typo';

function result(tokens: DictationToken[], right: number, total: number): DictationResult {
  return {
    tokens,
    right,
    total,
    score: total === 0 ? 1 : right / total,
    perfect: right === total && tokens.every((t) => t.mark !== 'extra'),
    missedWords: tokens.filter((t) => t.mark === 'wrong' || t.mark === 'missing').map((t) => bare(t.text)),
  };
}

/** Compares `typed` with `expected`. */
export function checkDictation(expected: string, typed: string): DictationResult {
  const exp = toUnits(expected);
  const got = toUnits(typed);
  const ops = align(exp.units, got.units);
  const tokens: DictationToken[] = [];
  let right = 0;
  let total = 0;
  // Units of one written word (a contraction, a number group) are judged together.
  let k = 0;
  while (k < ops.length) {
    const op = ops[k]!;
    if (op.e === null) {
      tokens.push(token('extra', '', got.textOfUnits([op.g!])));
      k++;
      continue;
    }
    const from = exp.units[op.e]!.from;
    const group: Step[] = [];
    while (k < ops.length) {
      const o = ops[k]!;
      if (!(o.e === null ? insideGroup(ops, k, exp, from) : exp.units[o.e]!.from === from)) break;
      group.push(o);
      k++;
    }
    const eUnits = group.filter((g) => g.e !== null).map((g) => exp.units[g.e!]!);
    const gIdx = group.filter((g) => g.g !== null).map((g) => g.g!);
    const text = exp.textOf(eUnits);
    if (eUnits.every((u) => u.optional)) {
      // A filler ("um"): never required; typed or not, it is not counted.
      if (group.some((g) => g.kind === 'match' || g.kind === 'typo')) tokens.push(token('correct', text));
      continue;
    }
    total++;
    const kinds = new Set(group.filter((g) => !(g.e !== null && exp.units[g.e]!.optional && g.kind === 'del')).map((g) => g.kind));
    if ([...kinds].every((x) => x === 'match')) {
      right++;
      tokens.push(token('correct', text));
    } else if ([...kinds].every((x) => x === 'match' || x === 'typo')) {
      right++;
      tokens.push(token('typo', text, got.textOfUnits(gIdx)));
    } else if (gIdx.length === 0) {
      tokens.push(token('missing', text));
    } else {
      tokens.push(token('wrong', text, got.textOfUnits(gIdx)));
    }
  }
  return result(tokens, right, total);
}

/**
 * Whether the insertion at ops[k] sits between two units of the same written word
 * (then it belongs to that word, e.g. typed "do n't" for "don't").
 */
function insideGroup(ops: Step[], k: number, exp: Units, from: number): boolean {
  for (let j = k + 1; j < ops.length; j++) {
    const e = ops[j]!.e;
    if (e !== null) return exp.units[e]!.from === from;
  }
  return false;
}

const LETTER = /[\p{L}\p{N}]/u;

/** The first letter of every word and a line for the rest ("T_____ h___"), as a hint. */
export function dictationHint(sentence: string): string {
  return sentence
    .split(/\s+/)
    .filter((w) => w.length > 0)
    .map((w) => {
      let seenLetter = false;
      return Array.from(w)
        .map((c) => {
          if (!LETTER.test(c)) return c;
          if (!seenLetter) {
            seenLetter = true;
            return c;
          }
          return '_';
        })
        .join('');
    })
    .join(' ');
}

/** Number of words in `s` (for picking sentences of a good length). */
export const wordCount = (s: string) => (s.match(/[\p{L}\p{N}]+(?:['’][\p{L}]+)?/gu) ?? []).length;

const bare = (s: string) => s.replace(/^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$/gu, '');

// ------------------------------------------------------------------ normalising

interface Unit {
  norm: string;
  /** Range of source words (inclusive) this unit comes from. */
  from: number;
  to: number;
  optional: boolean;
}

class Units {
  constructor(
    /** Source words with their punctuation, as written. */
    readonly words: string[],
    readonly units: Unit[],
  ) {}

  /** The source words covered by `us`, as written. */
  textOf(us: Unit[]): string {
    const lo = Math.min(...us.map((u) => u.from));
    const hi = Math.max(...us.map((u) => u.to));
    return this.words.slice(lo, hi + 1).join(' ');
  }

  textOfUnits(idx: number[]): string {
    return this.textOf(idx.map((i) => this.units[i]!));
  }
}

const FILLERS = new Set(['um', 'uh', 'erm', 'er', 'hmm', 'mm', 'ah', 'uhm', 'umm']);

/** Words after which "is/has" can be written "'s" and "would/had" "'d". */
const PRONOUNS = new Set(['i', 'you', 'he', 'she', 'it', 'we', 'they', 'that', 'there', 'here', 'who', 'what', 'where', 'when', 'why', 'how', 'this']);

/** Contractions often typed without the apostrophe, and spoken forms. */
const BARE_CONTRACTIONS: Record<string, string[]> = {
  dont: ['do', 'not'],
  doesnt: ['does', 'not'],
  didnt: ['did', 'not'],
  isnt: ['is', 'not'],
  arent: ['are', 'not'],
  wasnt: ['was', 'not'],
  werent: ['were', 'not'],
  havent: ['have', 'not'],
  hasnt: ['has', 'not'],
  hadnt: ['had', 'not'],
  couldnt: ['could', 'not'],
  shouldnt: ['should', 'not'],
  wouldnt: ['would', 'not'],
  mustnt: ['must', 'not'],
  cant: ['can', 'not'],
  cannot: ['can', 'not'],
  wont: ['will', 'not'],
  im: ['i', 'am'],
  ive: ['i', 'have'],
  youre: ['you', 'are'],
  youve: ['you', 'have'],
  youll: ['you', 'will'],
  theyre: ['they', 'are'],
  theyve: ['they', 'have'],
  weve: ['we', 'have'],
  thats: ['that', 'is'],
  whats: ['what', 'is'],
  theres: ['there', 'is'],
  gonna: ['going', 'to'],
  wanna: ['want', 'to'],
  gotta: ['got', 'to'],
  alright: ['all', 'right'],
};

/** Spelling variants -> one form. */
const VARIANTS: Record<string, string> = {
  colour: 'color',
  colours: 'colors',
  favourite: 'favorite',
  favourites: 'favorites',
  favour: 'favor',
  honour: 'honor',
  labour: 'labor',
  neighbour: 'neighbor',
  neighbours: 'neighbors',
  behaviour: 'behavior',
  centre: 'center',
  centres: 'centers',
  metre: 'meter',
  metres: 'meters',
  theatre: 'theater',
  litre: 'liter',
  realise: 'realize',
  realised: 'realized',
  organise: 'organize',
  organised: 'organized',
  recognise: 'recognize',
  apologise: 'apologize',
  travelled: 'traveled',
  travelling: 'traveling',
  cancelled: 'canceled',
  grey: 'gray',
  okay: 'ok',
  percent: '%',
  mr: 'mister',
  mrs: 'missus',
  dr: 'doctor',
  vs: 'versus',
  '&': 'and',
  til: 'until',
  till: 'until',
  cause: 'because',
  cuz: 'because',
};

const ONES: Record<string, number> = {
  zero: 0,
  one: 1,
  two: 2,
  three: 3,
  four: 4,
  five: 5,
  six: 6,
  seven: 7,
  eight: 8,
  nine: 9,
  ten: 10,
  eleven: 11,
  twelve: 12,
  thirteen: 13,
  fourteen: 14,
  fifteen: 15,
  sixteen: 16,
  seventeen: 17,
  eighteen: 18,
  nineteen: 19,
};
const TENS: Record<string, number> = { twenty: 20, thirty: 30, forty: 40, fifty: 50, sixty: 60, seventy: 70, eighty: 80, ninety: 90 };
const SCALES: Record<string, number> = { hundred: 100, thousand: 1000, million: 1000000, billion: 1000000000 };
const ORDINALS: Record<string, number> = {
  first: 1,
  second: 2,
  third: 3,
  fourth: 4,
  fifth: 5,
  sixth: 6,
  seventh: 7,
  eighth: 8,
  ninth: 9,
  tenth: 10,
  eleventh: 11,
  twelfth: 12,
  thirteenth: 13,
  fourteenth: 14,
  fifteenth: 15,
  sixteenth: 16,
  seventeenth: 17,
  eighteenth: 18,
  nineteenth: 19,
  twentieth: 20,
  thirtieth: 30,
};

const own = <T>(m: Record<string, T>, k: string): T | undefined => (Object.hasOwn(m, k) ? m[k] : undefined);

/** A cleaned word: lower case, straight apostrophes, no surrounding punctuation. */
function clean(w: string): string {
  let s = w.toLowerCase().replace(/[’‘`´]/g, "'");
  s = s.replace(/^[^\p{L}\p{N}$%&']+|[^\p{L}\p{N}%&']+$/gu, '');
  s = s.replace(/^'+/, '');
  // Plural possessive: "parents'" = "parents".
  return s.endsWith("s'") ? s.slice(0, -1) : s.replace(/'+$/, '');
}

type Piece = [string, number];

function toUnits(text: string): Units {
  const words = text
    .trim()
    .split(/\s+/)
    .filter((w) => w.length > 0);
  // 1. Each source word -> raw pieces (hyphens, $5, 50%, 1,000, 21st), with its index.
  const pieces: Piece[] = [];
  words.forEach((word, i) => {
    for (let part of clean(word).split(/[-–—/]+/)) {
      if (part === '') continue;
      if (/^\$\d/.test(part)) {
        pieces.push([part.slice(1).replace(/,/g, ''), i], ['dollars', i]);
        continue;
      }
      if (/^\d[\d,.]*%$/.test(part)) {
        pieces.push([part.slice(0, -1).replace(/,/g, ''), i], ['%', i]);
        continue;
      }
      if (/^\d{1,3}(,\d{3})+(\.\d+)?$/.test(part)) part = part.replace(/,/g, '');
      const ord = /^(\d+)(st|nd|rd|th)$/.exec(part);
      pieces.push([ord ? `#${ord[1]}` : part, i]);
    }
  });
  // 2. Numbers, ordinals, contractions, variants -> comparable units.
  const units: Unit[] = [];
  let k = 0;
  while (k < pieces.length) {
    const [p, i] = pieces[k]!;
    const num = readNumber(pieces, k);
    if (num) {
      const [value, end] = num;
      // "twenty first" = 21st.
      const ord = end < pieces.length ? own(ORDINALS, pieces[end]![0]) : undefined;
      if (ord !== undefined && ord < 10 && value >= 20 && value % 10 === 0) {
        units.push({ norm: `#${value + ord}`, from: i, to: pieces[end]![1], optional: false });
        k = end + 1;
        continue;
      }
      units.push({ norm: `${value}`, from: i, to: pieces[end - 1]![1], optional: false });
      k = end;
      continue;
    }
    const ord = own(ORDINALS, p);
    if (ord !== undefined) units.push({ norm: `#${ord}`, from: i, to: i, optional: false });
    else for (const w of expand(p)) units.push({ norm: w, from: i, to: i, optional: FILLERS.has(w) });
    k++;
  }
  // 3. After a pronoun, "is"/"has" = "'s" and "would"/"had" = "'d" (it's = it is = it has).
  for (let j = 1; j < units.length; j++) {
    if (!PRONOUNS.has(units[j - 1]!.norm)) continue;
    const u = units[j]!;
    if (u.norm === 'is' || u.norm === 'has') u.norm = "'s";
    else if (u.norm === 'would' || u.norm === 'had') u.norm = "'d";
  }
  return new Units(words, units);
}

const NOT_BASES: Record<string, string> = { ca: 'can', wo: 'will', sha: 'shall', ai: 'am' };

/**
 * One written word -> its comparable unit(s): contractions are expanded ("don't" ->
 * do not), possessives lose the apostrophe ("John's" -> johns).
 */
function expand(w: string): string[] {
  const bareForm = own(BARE_CONTRACTIONS, w);
  if (bareForm) return bareForm;
  const v = own(VARIANTS, w);
  if (v) return [v];
  const m = /^([a-z]+)'([a-z]+)$/.exec(w);
  if (!m) return [w.replace(/'/g, '')];
  const a = m[1]!;
  const b = m[2]!;
  if (b === 't' && a.endsWith('n')) {
    const base = a.slice(0, -1);
    return [own(NOT_BASES, base) ?? base, 'not'];
  }
  switch (b) {
    case 'm':
      return [a, 'am'];
    case 're':
      return [a, 'are'];
    case 've':
      return [a, 'have'];
    case 'll':
      return [a, 'will'];
    case 'd':
      return [a, "'d"];
    case 's':
      if (a === 'let') return ['let', 'us'];
      if (PRONOUNS.has(a)) return [a, "'s"];
      return [`${a}s`]; // possessive or "John's here": "Johns"
  }
  return [`${a}${b}`];
}

/**
 * Reads a number at pieces[k] ("25", "twenty five", "one hundred and five", "a
 * thousand"): returns [value, end index exclusive], or null.
 */
function readNumber(pieces: Piece[], k: number): [number, number] | null {
  const first = pieces[k]![0];
  if (/^\d+$/.test(first)) return [parseInt(first, 10), k + 1];
  let total = 0;
  let current = 0;
  let j = k;
  let any = false;
  while (j < pieces.length) {
    const w = pieces[j]![0];
    const next = j + 1 < pieces.length ? pieces[j + 1]![0] : '';
    const one = own(ONES, w);
    const ten = own(TENS, w);
    const scale = own(SCALES, w);
    if (one !== undefined) current += one;
    else if (ten !== undefined) current += ten;
    else if (scale !== undefined && (any || j > k)) {
      if (current === 0) current = 1;
      if (scale === 100) current *= 100;
      else {
        total += current * scale;
        current = 0;
      }
    } else if (w === 'and' && any && (own(ONES, next) !== undefined || own(TENS, next) !== undefined)) {
      j++; // "one hundred and five"
      continue;
    } else if (w === 'a' && !any && j === k && own(SCALES, next) !== undefined) {
      j++; // "a hundred"
      continue;
    } else break;
    any = true;
    j++;
  }
  return any ? [total + current, j] : null;
}

// ------------------------------------------------------------------ aligning

type Op = 'match' | 'typo' | 'sub' | 'del' | 'ins';

interface Step {
  kind: Op;
  e: number | null;
  g: number | null;
}

function isTypo(expected: string, typed: string): boolean {
  if (expected.length < 5 || /^#?\d/.test(expected) || /\d/.test(typed)) return false;
  return damerau1(expected, typed);
}

/** Whether a and b are at most one edit apart (insert, delete, substitute, swap neighbours). */
export function damerau1(a: string, b: string): boolean {
  if (a === b) return true;
  const la = a.length;
  const lb = b.length;
  if (Math.abs(la - lb) > 1) return false;
  let i = 0;
  while (i < la && i < lb && a[i] === b[i]) i++;
  if (la === lb) {
    if (a.slice(i + 1) === b.slice(i + 1)) return true; // substitution
    return i + 1 < la && a[i] === b[i + 1] && a[i + 1] === b[i] && a.slice(i + 2) === b.slice(i + 2); // swap
  }
  return la > lb ? a.slice(i + 1) === b.slice(i) : a.slice(i) === b.slice(i + 1);
}

/** Cost of pairing two units, in quarters so a typo (1) is preferred over a substitution (5). */
const pairCost = (e: string, g: string) => (e === g ? 0 : isTypo(e, g) ? 1 : 5);

/** Edit-distance alignment of units. Optional (filler) units cost nothing to skip. */
function align(exp: Unit[], got: Unit[]): Step[] {
  const n = exp.length;
  const m = got.length;
  const INF = 1 << 30;
  const cost = Array.from({ length: n + 1 }, () => new Array<number>(m + 1).fill(INF));
  cost[0]![0] = 0;
  const skip = (u: Unit) => (u.optional ? 0 : 4);
  for (let i = 0; i <= n; i++) {
    for (let j = 0; j <= m; j++) {
      const c = cost[i]![j]!;
      if (i < n) cost[i + 1]![j] = Math.min(cost[i + 1]![j]!, c + skip(exp[i]!));
      if (j < m) cost[i]![j + 1] = Math.min(cost[i]![j + 1]!, c + 4);
      if (i < n && j < m) cost[i + 1]![j + 1] = Math.min(cost[i + 1]![j + 1]!, c + pairCost(exp[i]!.norm, got[j]!.norm));
    }
  }
  // Backtrack.
  const steps: Step[] = [];
  let i = n;
  let j = m;
  while (i > 0 || j > 0) {
    const c = cost[i]![j]!;
    if (i > 0 && j > 0) {
      const w = pairCost(exp[i - 1]!.norm, got[j - 1]!.norm);
      if (cost[i - 1]![j - 1]! + w === c) {
        steps.push({ kind: w === 0 ? 'match' : w === 1 ? 'typo' : 'sub', e: i - 1, g: j - 1 });
        i--;
        j--;
        continue;
      }
    }
    if (i > 0 && cost[i - 1]![j]! + skip(exp[i - 1]!) === c) {
      steps.push({ kind: 'del', e: i - 1, g: null });
      i--;
      continue;
    }
    steps.push({ kind: 'ins', e: null, g: j - 1 });
    j--;
  }
  return steps.reverse();
}
