'use client';

import type { MouseEvent, ReactNode } from 'react';

/**
 * "Notify me when the app launches" in the hero: jumps to the download card and puts the
 * cursor in its email field, so a phone visitor can type right away. Focus happens in the
 * tap itself (iOS only opens the keyboard then), and the default #download navigation is
 * replaced by pushState + scrollIntoView, because browsers drop focus when they follow a
 * fragment to an element that can't take focus.
 */
export function NotifyJump({ inputId, className, children }: { inputId: string; className?: string; children: ReactNode }) {
  const onClick = (e: MouseEvent<HTMLAnchorElement>) => {
    const card = document.getElementById('download');
    const input = document.getElementById(inputId);
    if (!card || !input) return; // plain jump
    e.preventDefault();
    if (window.location.hash !== '#download') window.history.pushState(null, '', '#download');
    input.focus({ preventScroll: true });
    card.scrollIntoView();
  };
  return (
    <a href="#download" className={className} onClick={onClick}>
      {children}
    </a>
  );
}
