'use client';

import { useSyncExternalStore } from 'react';

/** Whether a media query matches; false on the server and during hydration. */
/** Touch screens: no hover, or a coarse pointer (keyboard hints are left out there). */
export const TOUCH = '(hover: none), (pointer: coarse)';

export function useMedia(query: string): boolean {
  return useSyncExternalStore(
    (cb) => {
      const m = window.matchMedia(query);
      m.addEventListener('change', cb);
      return () => m.removeEventListener('change', cb);
    },
    () => window.matchMedia(query).matches,
    () => false,
  );
}
