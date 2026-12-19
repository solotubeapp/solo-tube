'use client';

import { applyTheme, Icon, useTheme } from '@solotube/ui';

/** Flips between dark (default) and light; the choice is remembered on this device. */
export function ThemeToggle({ toDark, toLight, className }: { toDark: string; toLight: string; className?: string }) {
  const theme = useTheme();
  const next = theme === 'dark' ? 'light' : 'dark';
  const label = next === 'dark' ? toDark : toLight;
  return (
    <button type="button" className={`ibtn tonal ${className ?? ''}`} aria-label={label} title={label} onClick={() => applyTheme(next)}>
      <Icon name={theme === 'dark' ? 'sun' : 'moon'} size={18} />
    </button>
  );
}
