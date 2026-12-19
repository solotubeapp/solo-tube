import type { ReactNode } from 'react';
import { copy, type Locale } from '@/content/landing';
import { config } from '@/lib/config';
import { Footer } from './Footer';
import { Nav } from './Nav';

/** Chrome for every page other than the landing page (legal pages, 404). */
export function PageShell({ children, locale = 'en' }: { children: ReactNode; locale?: Locale }) {
  const t = copy[locale];
  return (
    <>
      <Nav t={t} appBase={config.appBase} />
      <main id="main" tabIndex={-1}>
        {children}
      </main>
      <Footer t={t} appBase={config.appBase} supportEmail={config.supportEmail} />
    </>
  );
}
