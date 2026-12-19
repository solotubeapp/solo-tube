import Link from 'next/link';
import { config } from '@/lib/config';
import { LogoMark } from './Logo';
import { PageShell } from './PageShell';

export function NotFoundView() {
  return (
    <PageShell>
      <section className="container section" style={{ display: 'grid', justifyItems: 'center', gap: 18, textAlign: 'center' }}>
        <LogoMark size={72} id="nf" />
        <h1 className="section-title">This page isn’t here</h1>
        <p className="section-sub">The video or page you are looking for may have moved or been removed.</p>
        <p style={{ display: 'flex', flexWrap: 'wrap', gap: 12, justifyContent: 'center' }}>
          <Link className="btn btn-primary" href="/">
            Go to the homepage
          </Link>
          <a className="btn btn-ghost" href={config.appBase}>
            Open Solo Tube
          </a>
        </p>
      </section>
    </PageShell>
  );
}
