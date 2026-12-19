import { Logo } from '@solotube/ui';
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
          {/* A plain link: the static host does not serve Next's client-navigation payloads (*.txt). */}
          {/* eslint-disable-next-line @next/next/no-html-link-for-pages */}
          <a className="btn primary" href="/">
            Go to the homepage
          </a>
          <a className="btn ghost" href={config.appBase}>
            Open Solo Tube
          </a>
        </p>
      </section>
    </PageShell>
  );
}
