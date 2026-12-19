'use client';

import type { ReactNode } from 'react';

/**
 * "Notify me when the app launches" in the hero: jumps to the download card and puts the
 * cursor in its email field, so a phone visitor can type right away (focus happens in the
 * tap itself, which iOS needs to open the keyboard).
 */
export function NotifyJump({ inputId, className, children }: { inputId: string; className?: string; children: ReactNode }) {
  return (
    <a href="#download" className={className} onClick={() => document.getElementById(inputId)?.focus({ preventScroll: true })}>
      {children}
    </a>
  );
}
