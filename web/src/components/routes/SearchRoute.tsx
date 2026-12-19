import type { Metadata } from 'next';
import { Suspense } from 'react';
import { messages, type Locale } from '@/i18n/messages';
import { getLibrary } from '@/lib/data/library';
import { SearchView } from '@/components/search/SearchView';

export function searchMetadata(locale: Locale): Metadata {
  // Results depend on the query: never indexed.
  return { title: messages(locale).search.title, robots: { index: false, follow: true } };
}

/** Search reads ?q= in the browser (the static build has one page for every query). */
export async function SearchRoute() {
  const library = await getLibrary();
  return (
    <Suspense>
      <SearchView library={library} />
    </Suspense>
  );
}
