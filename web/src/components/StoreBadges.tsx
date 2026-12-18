import { config } from '@/lib/config';
import type { Landing } from '@/content/landing';
import { IconPhone } from './Icons';
import styles from './StoreBadges.module.css';

// Store buttons. Until APP_STORE_URL / PLAY_STORE_URL are set they render as
// non-interactive "coming soon" badges. Swap in the official badge artwork from Apple
// and Google once the listings are live (their guidelines require it).

export function StoreBadges({ t, compact = false }: { t: Landing['stores']; compact?: boolean }) {
  const stores = [
    { key: 'ios', url: config.appStoreUrl, top: t.downloadOn, name: t.appStore, glyph: <IconPhone size={22} /> },
    { key: 'android', url: config.playStoreUrl, top: t.getOn, name: t.playStore, glyph: <IconPhone size={22} /> },
  ];
  return (
    <ul className={`${styles.badges} ${compact ? styles.compact : ''}`} aria-label="App stores">
      {stores.map((s) => {
        const body = (
          <>
            {s.glyph}
            <span className={styles.text}>
              <span className={styles.top}>{s.url ? s.top : t.soon}</span>
              <span className={styles.name}>{s.name}</span>
            </span>
          </>
        );
        return (
          <li key={s.key}>
            {s.url ? (
              <a className={styles.badge} href={s.url} rel="noopener" target="_blank">
                {body}
              </a>
            ) : (
              <span className={`${styles.badge} ${styles.soon}`} aria-label={`${s.name}: ${t.soon}`}>
                {body}
              </span>
            )}
          </li>
        );
      })}
    </ul>
  );
}
