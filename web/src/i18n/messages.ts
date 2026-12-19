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

/** localStorage key for the site language the learner picked in Settings. */
export const LANG_KEY = 'st.lang';

/**
 * Blocking script for the English home page: someone who picked Tiếng Việt in Settings
 * lands on /vi when they open the site again. Runs only on a full page load, so links
 * inside the app (and a later pick of English) are never overridden.
 */
export const langRedirectScript = `try{if(localStorage.getItem('${LANG_KEY}')==='vi')location.replace('/vi'+location.search+location.hash)}catch(e){}`;
