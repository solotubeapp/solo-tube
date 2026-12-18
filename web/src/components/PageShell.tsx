import type { ReactNode } from 'react';
import { en } from '@/content/landing';
import { Footer } from './Footer';
import { Header } from './Header';

/** Chrome for every English page other than the landing page. */
export function PageShell({ children }: { children: ReactNode }) {
  return (
    <>
      <Header t={en} />
      <main id="main">{children}</main>
      <Footer t={en} />
    </>
  );
}
