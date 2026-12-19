'use client';

import { useEffect, useRef, type ReactNode } from 'react';
import { createPortal } from 'react-dom';

const FOCUSABLE = 'a[href],button:not([disabled]),input:not([disabled]),select,textarea,[tabindex]:not([tabindex="-1"])';

/**
 * Modal layer: scrim, Escape and scrim click close it, focus moves in and is kept
 * inside (Tab wraps), focus returns to the opener on close, and the page behind
 * doesn't scroll. `variant` picks the frame: a centered card (becomes a bottom sheet on
 * phones with `sheetOnPhone`), or a bare layer for custom frames (drawer).
 */
export function Dialog({
  label,
  onClose,
  children,
  className = '',
  sheetOnPhone = false,
  bare = false,
}: {
  label: string;
  onClose: () => void;
  children: ReactNode;
  className?: string;
  sheetOnPhone?: boolean;
  bare?: boolean;
}) {
  const box = useRef<HTMLDivElement>(null);
  const close = useRef(onClose);
  useEffect(() => {
    close.current = onClose;
  });

  useEffect(() => {
    const opener = document.activeElement as HTMLElement | null;
    const el = box.current!;
    (el.querySelector<HTMLElement>('[data-autofocus]') ?? el.querySelector<HTMLElement>(FOCUSABLE) ?? el).focus();
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        e.stopPropagation();
        close.current();
        return;
      }
      if (e.key !== 'Tab') return;
      const items = [...el.querySelectorAll<HTMLElement>(FOCUSABLE)];
      if (items.length === 0) return e.preventDefault();
      const first = items[0]!;
      const last = items[items.length - 1]!;
      if (e.shiftKey && document.activeElement === first) {
        e.preventDefault();
        last.focus();
      } else if (!e.shiftKey && document.activeElement === last) {
        e.preventDefault();
        first.focus();
      }
    };
    document.addEventListener('keydown', onKey, true);
    const overflow = document.body.style.overflow;
    document.body.style.overflow = 'hidden';
    return () => {
      document.removeEventListener('keydown', onKey, true);
      document.body.style.overflow = overflow;
      opener?.focus?.();
    };
  }, []);

  return createPortal(
    <>
      <div className="scrim" onClick={() => close.current()} data-testid="scrim" />
      {bare ? (
        <div ref={box} role="dialog" aria-modal="true" aria-label={label} tabIndex={-1} className={className}>
          {children}
        </div>
      ) : (
        <div className={`dialogWrap ${sheetOnPhone ? 'asSheet' : ''}`} onClick={(e) => e.target === e.currentTarget && close.current()}>
          <div ref={box} role="dialog" aria-modal="true" aria-label={label} tabIndex={-1} className={`modal ${className}`}>
            {sheetOnPhone && <div className="grab show-phone" aria-hidden="true" />}
            {children}
          </div>
        </div>
      )}
    </>,
    document.body,
  );
}
