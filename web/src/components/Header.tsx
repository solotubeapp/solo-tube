import Link from 'next/link';
import { config } from '@/lib/config';
import type { Landing } from '@/content/landing';
import { IconGlobe } from './Icons';
import { Wordmark } from './Logo';
import { ThemeToggle } from './ThemeToggle';
import styles from './Header.module.css';

/** Site header. On the landing page nav items are in-page anchors; elsewhere they lead back to it. */
export function Header({ t, onLanding = false }: { t: Landing; onLanding?: boolean }) {
  const home = t.locale === 'vi' ? '/vi' : '/';
  const anchor = (id: string) => (onLanding ? `#${id}` : `${home === '/' ? '' : home}/#${id}`);
  const nav = [
    { id: 'features', label: t.nav.features },
    { id: 'how', label: t.nav.how },
    { id: 'pricing', label: t.nav.pricing },
    { id: 'faq', label: t.nav.faq },
  ];
  return (
    <header className={styles.header}>
      <a className="skip-link" href="#main">
        {t.nav.skip}
      </a>
      <div className={`container ${styles.bar}`}>
        <Link href={home} className={styles.brand} aria-label="Solo Tube home">
          <Wordmark size={30} id="hdr" />
        </Link>
        <nav aria-label="Main" className={styles.nav}>
          <ul>
            {nav.map((n) => (
              <li key={n.id}>
                <a href={anchor(n.id)}>{n.label}</a>
              </li>
            ))}
          </ul>
        </nav>
        <div className={styles.actions}>
          <Link
            href={t.langSwitch.otherHref}
            className={styles.lang}
            hrefLang={t.locale === 'vi' ? 'en' : 'vi'}
            lang={t.locale === 'vi' ? 'en' : 'vi'}
            aria-label={t.langSwitch.other}
          >
            <IconGlobe size={18} />
            <span>{t.locale === 'vi' ? 'EN' : 'VI'}</span>
          </Link>
          <ThemeToggle toDark={t.theme.toDark} toLight={t.theme.toLight} />
          <a href={config.appBase} className={`btn btn-primary btn-sm ${styles.cta}`}>
            {t.nav.openApp}
          </a>
        </div>
      </div>
    </header>
  );
}
