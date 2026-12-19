import type { Metadata } from 'next';
import { messages, type Locale } from '@/i18n/messages';
import { getLibrary } from '@/lib/data/library';
import { FollowingView, HistoryView, LibraryView, SavedView } from '@/components/library/LibraryViews';
import { SettingsView } from '@/components/library/SettingsView';

export type LibraryPage = 'library' | 'history' | 'saved' | 'following' | 'settings';

const VIEWS = { library: LibraryView, history: HistoryView, saved: SavedView, following: FollowingView, settings: SettingsView } as const;

/** This browser's own pages: never indexed. */
export function libraryMetadata(locale: Locale, page: LibraryPage): Metadata {
  const t = messages(locale);
  const l = t.library;
  const meta = {
    library: [l.title, l.description],
    history: [l.history, l.historyDescription],
    saved: [l.saved, l.savedDescription],
    following: [l.following, l.followingDescription],
    settings: [t.settings.title, t.settings.description],
  }[page];
  return { title: meta[0], description: meta[1], robots: { index: false, follow: true } };
}

export async function LibraryRoute({ page }: { page: LibraryPage }) {
  const View = VIEWS[page];
  return <View library={await getLibrary()} />;
}
