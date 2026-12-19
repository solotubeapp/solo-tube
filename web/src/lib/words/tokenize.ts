/** A word in a subtitle line that can be clicked. */
export interface WordToken {
  /** As displayed, with its punctuation ("resources,"). */
  text: string;
  /** Letters and digits only ("resources"); '' for pure punctuation ("—"). */
  word: string;
  /** Offset of `text` in the line. */
  start: number;
}

const WORD = /[\p{L}\p{N}]+(?:['’-][\p{L}\p{N}]+)*/u;

/** Splits a line on spaces, like the app (subtitle_band.dart), so word indexes match. */
export function tokenize(line: string): WordToken[] {
  const out: WordToken[] = [];
  let pos = 0;
  for (const part of line.split(' ')) {
    out.push({ text: part, word: WORD.exec(part)?.[0] ?? '', start: pos });
    pos += part.length + 1;
  }
  return out;
}

/** Dictionary key of a word: lower case, straight apostrophe, no edge punctuation or "'s". */
export function normalizeWord(s: string): string {
  let w = s.trim().toLowerCase().replace(/’/g, "'");
  w = w.replace(/^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$/gu, '');
  if (w.endsWith("'s")) w = w.slice(0, -2);
  return w;
}

/** Typographic apostrophes for display ("doesn't" -> "doesn’t"). */
export const curly = (s: string) => s.replace(/'/g, '’');
