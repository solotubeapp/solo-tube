import { isDue, type SavedWord } from '@/lib/store/learner';

/** One flashcard review: the words still to show (a missed word goes to the back), and the tally. */
export interface ReviewSession {
  queue: string[];
  total: number;
  gotIt: number;
  again: number;
}

/** The longest review in one go; the rest waits for the next one. */
export const REVIEW_LIMIT = 30;

/** Due words, the longest overdue first, then new words in the order they were saved. */
export function startReview(words: readonly SavedWord[], now: number, limit = REVIEW_LIMIT): ReviewSession {
  const due = words.filter((w) => w.card && isDue(w, now)).sort((a, b) => a.card!.due - b.card!.due);
  const fresh = words.filter((w) => !w.card).sort((a, b) => a.savedAt - b.savedAt);
  const queue = [...due, ...fresh].slice(0, limit).map((w) => w.lemma);
  return { queue, total: queue.length, gotIt: 0, again: 0 };
}

/** Answers the card in front: "Got it" takes it out, "Study again" puts it at the back. */
export function answer(s: ReviewSession, gotIt: boolean): ReviewSession {
  const [head, ...rest] = s.queue;
  if (head === undefined) return s;
  return gotIt ? { ...s, queue: rest, gotIt: s.gotIt + 1 } : { ...s, queue: [...rest, head], again: s.again + 1 };
}

/** Skips a word that is no longer saved (removed in another tab). */
export const skipMissing = (s: ReviewSession, saved: ReadonlySet<string>): ReviewSession => ({ ...s, queue: s.queue.filter((l) => saved.has(l)) });

/** When the next card comes due after this review (null when nothing is scheduled). */
export function nextDue(words: readonly SavedWord[]): number | null {
  const dues = words.flatMap((w) => (w.card ? [w.card.due] : []));
  return dues.length ? Math.min(...dues) : null;
}
