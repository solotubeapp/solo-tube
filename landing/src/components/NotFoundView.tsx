import { Logo } from '@solotube/ui';
import Link from 'next/link';
import { config } from '@/lib/config';
import { PageShell } from './PageShell';

export function NotFoundView() {
  return (
    <PageShell>
      <section className="container" style={{ display: 'grid', justifyItems: 'center', gap: 18, textAlign: 'center', padding: '96px 20px' }}>
        <Logo size={72} title={null} />
        <h1 className="h1">This page isn’t here</h1>
        <p className="muted">The page you are looking for may have moved or been removed.</p>
        <p style={{ display: 'flex', flexWrap: 'wrap', gap: 12, justifyContent: 'center' }}>
          <Link className="btn primary" href="/">
            Go to the homepage
          </Link>
          <a className="btn ghost" href={config.appBase}>
            Open Solo Tube
          </a>
        </p>
      </section>
    </PageShell>
  );
}
