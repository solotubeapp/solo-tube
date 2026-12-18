import type { ReactNode } from 'react';
import { PageShell } from './PageShell';
import styles from './LegalPage.module.css';

export const LEGAL_UPDATED = 'December 18, 2026';

/** Long-form page (policies, support): readable measure, table of contents on wide screens. */
export function LegalPage({
  eyebrow,
  title,
  intro,
  updated = LEGAL_UPDATED,
  toc,
  children,
}: {
  eyebrow: string;
  title: string;
  intro?: ReactNode;
  updated?: string | null;
  toc?: readonly { id: string; label: string }[];
  children: ReactNode;
}) {
  return (
    <PageShell>
      <div className={`container ${styles.wrap}`}>
        <header className={styles.head}>
          <p className="eyebrow">{eyebrow}</p>
          <h1>{title}</h1>
          {updated ? <p className={styles.updated}>Last updated: {updated}</p> : null}
          {intro ? <div className={styles.intro}>{intro}</div> : null}
        </header>
        <div className={toc ? styles.withToc : undefined}>
          {toc ? (
            <nav aria-label="On this page" className={styles.toc}>
              <p>On this page</p>
              <ol>
                {toc.map((x) => (
                  <li key={x.id}>
                    <a href={`#${x.id}`}>{x.label}</a>
                  </li>
                ))}
              </ol>
            </nav>
          ) : null}
          <div className={styles.prose}>{children}</div>
        </div>
      </div>
    </PageShell>
  );
}
