import { en, type Messages } from './en';
import { vi } from './vi';

/** Server-safe: the messages and paths of a locale (index.tsx adds the React context). */
export type Locale = 'en' | 'vi';
export const LOCALES: readonly Locale[] = ['en', 'vi'];

export const messages = (l: Locale): Messages => (l === 'vi' ? vi : en);

/** Path in the locale's site: English at /, Vietnamese under /vi. */
export function localePath(l: Locale, path: string): string {
  const p = path.startsWith('/') ? path : `/${path}`;
  if (l === 'en') return p;
  return p === '/' ? '/vi' : `/vi${p}`;
}
