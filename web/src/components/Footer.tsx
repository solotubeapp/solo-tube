import Link from 'next/link';
import { config } from '@/lib/config';
import type { Landing } from '@/content/landing';
import { TOPICS } from '@/lib/topics';
import { Wordmark } from './Logo';
import { StoreBadges } from './StoreBadges';
import styles from './Footer.module.css';

export function Footer({ t }: { t: Landing }) {
  const home = t.locale === 'vi' ? '/vi' : '';
  const f = t.footer;
  return (
    <footer className={styles.footer}>
      <div className={`container ${styles.grid}`}>
        <div className={styles.brand}>
          <Wordmark size={32} id="ftr" />
          <p className={styles.tagline}>{f.tagline}</p>
          <StoreBadges t={t.stores} compact />
        </div>
        <nav aria-label={f.product} className={styles.col}>
          <h2>{f.product}</h2>
          <ul>
            <li>
              <a href={`${home}/#features`}>{t.nav.features}</a>
            </li>
            <li>
              <a href={`${home}/#pricing`}>{t.nav.pricing}</a>
            </li>
            <li>
              <a href={`${home}/#faq`}>{t.nav.faq}</a>
            </li>
            <li>
              <a href={config.appBase}>{f.links.webApp}</a>
            </li>
          </ul>
        </nav>
        <nav aria-label={f.explore} className={styles.col}>
          <h2>{f.explore}</h2>
          <ul>
            {TOPICS.filter((x) => ['business', 'tech', 'science', 'history', 'travel'].includes(x.slug)).map((x) => (
              <li key={x.slug}>
                <Link href={`/topics/${x.slug}`}>{x.name}</Link>
              </li>
            ))}
          </ul>
        </nav>
        <nav aria-label={f.legal} className={styles.col}>
          <h2>{f.legal}</h2>
          <ul>
            <li>
              <Link href="/privacy">{f.links.privacy}</Link>
            </li>
            <li>
              <Link href="/terms">{f.links.terms}</Link>
            </li>
            <li>
              <Link href="/support">{f.links.support}</Link>
            </li>
            <li>
              <Link href="/delete-account">{f.links.deleteAccount}</Link>
            </li>
          </ul>
        </nav>
      </div>
      <div className="container">
        <div className={styles.bottom}>
          <p>
            © {new Date().getFullYear()} Solo Tube. {f.rights}
          </p>
          <p className={styles.disclaimer}>{f.disclaimer}</p>
        </div>
      </div>
    </footer>
  );
}
