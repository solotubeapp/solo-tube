'use client';

import { createContext, useCallback, useContext, type ReactNode } from 'react';
import { localePath, messages, type Locale } from './messages';

export { LANG_KEY, LOCALES, langRedirectScript, localePath, messages, type Locale } from './messages';

/** The same page in the other language ("/vi/watch/x" <-> "/watch/x"). */
export function switchLocalePath(path: string, to: Locale): string {
  const bare = path === '/vi' ? '/' : path.startsWith('/vi/') ? path.slice(3) : path;
  return localePath(to, bare);
}

/** "determiner, pronoun" in the site's language (each part through `map`, unknown parts as they are). */
export const posLabel = (map: Record<string, string>, pos: string) =>
  pos
    .split(/\s*,\s*/)
    .map((p) => map[p] ?? p)
    .join(', ');

const LocaleContext = createContext<Locale>('en');

export function I18nProvider({ locale, children }: { locale: Locale; children: ReactNode }) {
  return <LocaleContext.Provider value={locale}>{children}</LocaleContext.Provider>;
}

export const useLocale = () => useContext(LocaleContext);
export const useT = () => messages(useContext(LocaleContext));

/** Builds links for the current locale. */
export function useHref() {
  const l = useContext(LocaleContext);
  return useCallback((path: string) => localePath(l, path), [l]);
}
