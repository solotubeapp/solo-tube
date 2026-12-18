'use client';

import { useEffect, useState } from 'react';
import { IconMoon, IconSun } from './Icons';
import styles from './ThemeToggle.module.css';

export const THEME_KEY = 'st-theme';

/** Runs before first paint (see RootShell) so a saved theme never flashes. */
export const themeInitScript = `(function(){try{var t=localStorage.getItem('${THEME_KEY}');if(t==='light'||t==='dark')document.documentElement.setAttribute('data-theme',t)}catch(e){}})()`;

function effectiveTheme(): 'light' | 'dark' {
  const set = document.documentElement.getAttribute('data-theme');
  if (set === 'light' || set === 'dark') return set;
  return window.matchMedia('(prefers-color-scheme: light)').matches ? 'light' : 'dark';
}

/** Flips between light and dark. Until the visitor picks one, the system setting applies. */
export function ThemeToggle({ toDark, toLight }: { toDark: string; toLight: string }) {
  const [theme, setTheme] = useState<'light' | 'dark' | null>(null);

  useEffect(() => {
    const sync = () => setTheme(effectiveTheme());
    sync();
    const mq = window.matchMedia('(prefers-color-scheme: light)');
    mq.addEventListener('change', sync);
    return () => mq.removeEventListener('change', sync);
  }, []);

  const toggle = () => {
    const next = effectiveTheme() === 'dark' ? 'light' : 'dark';
    document.documentElement.setAttribute('data-theme', next);
    try {
      localStorage.setItem(THEME_KEY, next);
    } catch {
      // Private mode: the choice lasts for this page only.
    }
    setTheme(next);
  };

  const label = theme === 'light' ? toDark : toLight;
  return (
    <button type="button" className={styles.toggle} onClick={toggle} aria-label={theme ? label : `${toLight} / ${toDark}`} title={theme ? label : undefined}>
      <span className={styles.sun}>
        <IconSun size={20} />
      </span>
      <span className={styles.moon}>
        <IconMoon size={20} />
      </span>
    </button>
  );
}
