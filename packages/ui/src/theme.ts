import { useSyncExternalStore } from 'react';

/** Colour theme of the page: the class on <html> ("t-dark" / "t-light"). Dark is the default. */
export type Theme = 'dark' | 'light';

export const THEME_STORAGE_KEY = 'solotube.theme';

export function parseTheme(v: unknown): Theme {
  return v === 'light' ? 'light' : 'dark';
}

/**
 * Runs before first paint (inline in <head>): applies the saved theme so a light-mode
 * learner never sees a dark flash. Kept tiny and dependency-free; storage errors
 * (private mode, blocked cookies) leave the default.
 */
export const themeInitScript = `(function(){var t='dark';try{if(localStorage.getItem(${JSON.stringify(THEME_STORAGE_KEY)})==='light')t='light'}catch(e){}var c=document.documentElement.classList;c.remove('t-dark','t-light');c.add('t-'+t)})();`;

/** Applies and remembers a theme on the live page. */
export function applyTheme(theme: Theme, doc: Document = document, storage: Pick<Storage, 'setItem'> | null = safeStorage()): void {
  const c = doc.documentElement.classList;
  c.remove('t-dark', 't-light');
  c.add(`t-${theme}`);
  try {
    storage?.setItem(THEME_STORAGE_KEY, theme);
  } catch {
    // Storage full or blocked: the theme still applies for this visit.
  }
}

export function currentTheme(doc: Document = document): Theme {
  return doc.documentElement.classList.contains('t-light') ? 'light' : 'dark';
}

function safeStorage(): Storage | null {
  try {
    return window.localStorage;
  } catch {
    return null;
  }
}

function subscribeTheme(onChange: () => void): () => void {
  const o = new MutationObserver(onChange);
  o.observe(document.documentElement, { attributes: true, attributeFilter: ['class'] });
  return () => o.disconnect();
}

/** The live page theme; re-renders when it changes (any toggle, any tab of the page). */
export function useTheme(): Theme {
  return useSyncExternalStore(subscribeTheme, () => currentTheme(), () => 'dark');
}
