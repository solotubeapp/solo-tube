import type { Metadata } from 'next';
import { messages, type Locale } from '@/i18n/messages';
import { getLibrary } from '@/lib/data/library';
import { ReviewView } from '@/components/words/ReviewView';
import { WordsView } from '@/components/words/WordsView';

/** Words and flashcards are this browser's own: never indexed. */
export function wordsMetadata(locale: Locale, page: 'words' | 'review'): Metadata {
  const t = messages(locale);
  return { title: page === 'words' ? t.words.title : t.review.title, description: t.words.description, robots: { index: false, follow: true } };
}

export async function WordsRoute() {
  return <WordsView library={await getLibrary()} />;
}

export async function ReviewRoute() {
  return <ReviewView library={await getLibrary()} />;
}
