import type { Metadata } from 'next';
import { messages, type Locale } from '@/i18n/messages';
import { getLibrary } from '@/lib/data/library';
import { DictationView } from '@/components/dictation/DictationView';
import { ReviewView } from '@/components/words/ReviewView';
import { WordsView } from '@/components/words/WordsView';

/** Words and flashcards are this browser's own: never indexed. */
export function wordsMetadata(locale: Locale, page: 'words' | 'review' | 'dictation'): Metadata {
  const t = messages(locale);
  const title = { words: t.words.title, review: t.review.title, dictation: t.dictation.title }[page];
  return { title, description: page === 'dictation' ? t.dictation.description : t.words.description, robots: { index: false, follow: true } };
}

export async function WordsRoute() {
  return <WordsView library={await getLibrary()} />;
}

export async function ReviewRoute() {
  return <ReviewView library={await getLibrary()} />;
}

export async function DictationRoute() {
  return <DictationView library={await getLibrary()} />;
}
