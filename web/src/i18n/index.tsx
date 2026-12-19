'use client';

import { createContext, useCallback, useContext, type ReactNode } from 'react';
import { en, type Messages } from './en';
import { vi } from './vi';

export type Locale = 'en' | 'vi';
export const LOCALES: readonly Locale[] = ['en', 'vi'];

export const messages = (l: Locale): Messages => (l === 'vi' ? vi : en);

/** Path in the locale's site: English at /, Vietnamese under /vi. */
export function localePath(l: Locale, path: string): string {
  const p = path.startsWith('/') ? path : `/${path}`;
  if (l === 'en') return p;
  return p === '/' ? '/vi' : `/vi${p}`;
}

/** The same page in the other language ("/vi/watch/x" <-> "/watch/x"). */
export function switchLocalePath(path: string, to: Locale): string {
  const bare = path === '/vi' ? '/' : path.startsWith('/vi/') ? path.slice(3) : path;
  return localePath(to, bare);
}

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
