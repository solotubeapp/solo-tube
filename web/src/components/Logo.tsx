// "Caption lens" app icon, identical to app/lib/widgets/logo.dart. Never recolour it,
// in light mode too. Gradient ids are prefixed so several logos can share a page.

export function LogoMark({ size = 32, id = 'lg', title }: { size?: number; id?: string; title?: string }) {
  return (
    <svg
      viewBox="0 0 100 100"
      width={size}
      height={size}
      xmlns="http://www.w3.org/2000/svg"
      role={title ? 'img' : undefined}
      aria-hidden={title ? undefined : true}
      aria-label={title}
      focusable="false"
    >
      <defs>
        <linearGradient id={`${id}-bg`} x1="0" y1="0" x2="1" y2="1">
          <stop offset="0" stopColor="#2A2A2A" />
          <stop offset="1" stopColor="#0E0E0E" />
        </linearGradient>
        <linearGradient id={`${id}-g`} x1="0" y1="0" x2="1" y2="1">
          <stop offset="0" stopColor="#5CEB93" />
          <stop offset="1" stopColor="#11963F" />
        </linearGradient>
        <radialGradient id={`${id}-r`} cx="0.5" cy="0.45" r="0.5">
          <stop offset="0" stopColor="#21CA59" stopOpacity="0.22" />
          <stop offset="1" stopColor="#21CA59" stopOpacity="0" />
        </radialGradient>
      </defs>
      <rect width="100" height="100" rx="22.5" fill={`url(#${id}-bg)`} />
      <rect width="100" height="100" rx="22.5" fill={`url(#${id}-r)`} />
      <rect x="0.6" y="0.6" width="98.8" height="98.8" rx="22" fill="none" stroke="#FFFFFF" strokeOpacity="0.10" strokeWidth="1.2" />
      <circle cx="50" cy="50" r="27" fill="none" stroke={`url(#${id}-g)`} strokeWidth="7.5" />
      <rect x="36" y="42.5" width="28" height="6.5" rx="3.25" fill="#FAFAFA" />
      <rect x="36" y="52.5" width="18" height="6.5" rx="3.25" fill="#F2D06B" />
      <path d="M30 33 A27 27 0 0 1 44 24" fill="none" stroke="#FFFFFF" strokeOpacity="0.55" strokeWidth="2.2" strokeLinecap="round" />
    </svg>
  );
}

export function Wordmark({ size = 30, id }: { size?: number; id?: string }) {
  return (
    <span style={{ display: 'inline-flex', alignItems: 'center', gap: size * 0.32 }}>
      <LogoMark size={size} id={id} />
      <span style={{ fontSize: size * 0.62, fontWeight: 800, letterSpacing: '-0.02em', lineHeight: 1 }}>Solo Tube</span>
    </span>
  );
}
