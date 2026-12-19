'use client';

import { useCallback, useState } from 'react';

/**
 * Tracks whether an image failed. An image can fail before React hydrates and attaches onError,
 * so the ref callback also checks an already-finished image with no pixels.
 */
export function useImageFailed() {
  const [failed, setFailed] = useState(false);
  const onError = useCallback(() => setFailed(true), []);
  const onMount = useCallback((img: HTMLImageElement | null) => {
    if (img?.complete && img.naturalWidth === 0) setFailed(true);
  }, []);
  return { failed, onError, onMount };
}

/** Initials of a channel ("Marques Brownlee" -> "MB", "Veritasium" -> "V"). */
export function initials(name: string): string {
  const words = name
    .replace(/[^\p{L}\p{N}\s-]/gu, ' ')
    .split(/[\s-]+/)
    .filter(Boolean);
  if (words.length === 0) return '?';
  if (words.length === 1) return words[0]!.slice(0, 1).toUpperCase();
  return (words[0]!.slice(0, 1) + words[1]!.slice(0, 1)).toUpperCase();
}

const GRADS = [
  ['#2E6EBF', '#173A6B'],
  ['#E39B5B', '#9C5426'],
  ['#4A4A4A', '#1A1A1A'],
  ['#3F7FCF', '#1C3F78'],
  ['#D9604C', '#8E2E21'],
  ['#3E9E6A', '#1D5A3A'],
] as const;

/** A stable colour for a name. */
export function gradientFor(name: string): readonly [string, string] {
  let h = 0;
  for (const c of name) h = (h * 31 + c.codePointAt(0)!) >>> 0;
  return GRADS[h % GRADS.length]!;
}

/** Channel avatar: the channel's picture from YouTube, or its initials if that can't load. */
export function Avatar({ name, src, size = 36 }: { name: string; src?: string; size?: number }) {
  const { failed, onError, onMount } = useImageFailed();
  const ini = initials(name);
  const [a, b] = gradientFor(name);
  return (
    <span
      className="av"
      aria-hidden="true"
      style={{
        width: size,
        height: size,
        fontSize: Math.round(size * (ini.length > 1 ? 0.36 : 0.44)),
        background: `linear-gradient(135deg,${a},${b})`,
        overflow: 'hidden',
        position: 'relative',
      }}
    >
      {/* The initials sit under the picture, so a picture that fails unnoticed (an error
          before hydration in WebKit) still leaves them visible. */}
      {ini}
      {src && !failed && (
        <img
          ref={onMount}
          src={src}
          alt=""
          width={size}
          height={size}
          loading="lazy"
          referrerPolicy="no-referrer"
          onError={onError}
          style={{ position: 'absolute', inset: 0, width: '100%', height: '100%', objectFit: 'cover' }}
        />
      )}
    </span>
  );
}
