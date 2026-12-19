'use client';

import { useSyncExternalStore } from 'react';
import { currentTheme, type Theme } from './theme';

function subscribeTheme(onChange: () => void): () => void {
  const o = new MutationObserver(onChange);
  o.observe(document.documentElement, { attributes: true, attributeFilter: ['class'] });
  return () => o.disconnect();
}

/** The live page theme; re-renders when it changes (any toggle, any tab of the page). */
export function useTheme(): Theme {
  return useSyncExternalStore(subscribeTheme, () => currentTheme(), () => 'dark');
}
