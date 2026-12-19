import { useId } from 'react';

/**
 * The approved "Caption lens" logo, copied exactly from the design (never recoloured).
 * Gradient ids are unique per instance so several logos can share a page.
 */
export function Logo({ size = 30, title = 'Solo Tube' }: { size?: number; title?: string | null }) {
  const id = useId().replace(/:/g, '');
  const labelled = title !== null;
  return (
    <svg
      width={size}
      height={size}
      viewBox="0 0 100 100"
      xmlns="http://www.w3.org/2000/svg"
      role={labelled ? 'img' : undefined}
      aria-label={labelled ? title : undefined}
      aria-hidden={labelled ? undefined : true}
    >
      <defs>
        <linearGradient id={`${id}bg`} x1="0" y1="0" x2="1" y2="1">
          <stop offset="0" stopColor="#2A2A2A" />
          <stop offset="1" stopColor="#0E0E0E" />
        </linearGradient>
        <linearGradient id={`${id}g`} x1="0" y1="0" x2="1" y2="1">
          <stop offset="0" stopColor="#5CEB93" />
          <stop offset="1" stopColor="#11963F" />
        </linearGradient>
        <radialGradient id={`${id}r`} cx="0.5" cy="0.45" r="0.5">
          <stop offset="0" stopColor="#21CA59" stopOpacity="0.22" />
          <stop offset="1" stopColor="#21CA59" stopOpacity="0" />
        </radialGradient>
      </defs>
      <rect width="100" height="100" rx="22.5" fill={`url(#${id}bg)`} />
      <rect width="100" height="100" rx="22.5" fill={`url(#${id}r)`} />
      <rect x="0.6" y="0.6" width="98.8" height="98.8" rx="22" fill="none" stroke="#FFFFFF" strokeOpacity="0.10" strokeWidth="1.2" />
      <circle cx="50" cy="50" r="27" fill="none" stroke={`url(#${id}g)`} strokeWidth="7.5" />
      <rect x="36" y="42.5" width="28" height="6.5" rx="3.25" fill="#FAFAFA" />
      <rect x="36" y="52.5" width="18" height="6.5" rx="3.25" fill="#F2D06B" />
      <path d="M30 33 A27 27 0 0 1 44 24" fill="none" stroke="#FFFFFF" strokeOpacity="0.55" strokeWidth="2.2" strokeLinecap="round" />
    </svg>
  );
}

/** Logo + "Solo Tube" word, as in the top bar. The text names the link, so the logo is decorative. */
export function Wordmark({ size = 30, fontSize = 19 }: { size?: number; fontSize?: number }) {
  return (
    <span className="wordmark" style={{ gap: Math.round(size * 0.3) }}>
      <Logo size={size} title={null} />
      <span style={{ fontSize }}>Solo Tube</span>
    </span>
  );
}
