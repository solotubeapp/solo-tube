import { render, screen } from '@testing-library/react';
import { renderToStaticMarkup } from 'react-dom/server';
import EnLayout, { metadata as enMeta } from './(en)/layout';
import NotFound from './(en)/not-found';
import Home, { metadata as homeMeta } from './(en)/page';
import DeleteAccount from './(en)/delete-account/page';
import Privacy from './(en)/privacy/page';
import Support from './(en)/support/page';
import Terms from './(en)/terms/page';
import ViLayout, { metadata as viMeta } from './(vi)/layout';
import HomeVi from './(vi)/vi/page';
import GlobalNotFound from './global-not-found';
import robots from './robots';
import sitemap from './sitemap';

vi.mock('next/og', () => ({
  ImageResponse: class {
    constructor(
      public element: unknown,
      public init: { width: number; height: number; fonts: unknown[] },
    ) {}
  },
}));

import type { ReactElement } from 'react';

/** Pages return an async server component element; resolve it the way React would. */
async function resolve(el: ReactElement): Promise<ReactElement> {
  const type = el.type as (p: unknown) => ReactElement | Promise<ReactElement>;
  return type(el.props);
}

describe('routes', () => {
  it('landing pages render', async () => {
    render(await resolve(Home()));
    expect(screen.getByRole('heading', { level: 1 })).toBeInTheDocument();
    expect(homeMeta.alternates?.canonical).toBe('/');
  });

  it('Vietnamese landing renders', async () => {
    render(await resolve(HomeVi()));
    expect(screen.getByRole('heading', { level: 1 })).toHaveTextContent('Học tiếng Anh');
  });

  it('legal pages render with headings', () => {
    for (const Page of [Privacy, Terms, Support, DeleteAccount]) {
      const { unmount } = render(<Page />);
      expect(screen.getByRole('heading', { level: 1 })).toBeInTheDocument();
      unmount();
    }
  });

  it('layouts set the document language', () => {
    expect(renderToStaticMarkup(<EnLayout>x</EnLayout>)).toContain('lang="en"');
    expect(renderToStaticMarkup(<ViLayout>x</ViLayout>)).toContain('lang="vi"');
    expect(enMeta.openGraph).toMatchObject({ locale: 'en_US' });
    expect(viMeta.openGraph).toMatchObject({ locale: 'vi_VN' });
  });

  it('404 pages', () => {
    render(<NotFound />);
    expect(screen.getAllByRole('heading', { name: /isn’t here/ })).toHaveLength(1);
    expect(renderToStaticMarkup(<GlobalNotFound />)).toContain('isn’t here');
  });

  it('sitemap lists every page with languages for the landing page', () => {
    const s = sitemap();
    expect(s.map((x) => new URL(x.url).pathname)).toEqual(['/', '/vi', '/support', '/privacy', '/terms', '/delete-account']);
    expect(s[0]!.alternates?.languages).toMatchObject({ vi: expect.stringMatching(/\/vi$/) });
    expect(s[2]!.alternates).toBeUndefined();
    expect(s[0]!.changeFrequency).toBe('weekly');
    expect(s[3]!.changeFrequency).toBe('yearly');
  });

  it('robots allows everything and names the sitemap', () => {
    expect(robots()).toMatchObject({ rules: [{ userAgent: '*', allow: '/' }], sitemap: expect.stringMatching(/sitemap\.xml$/) });
  });

  it('Open Graph images for both languages', async () => {
    const enOg = await import('./(en)/opengraph-image');
    const viOg = await import('./(vi)/vi/opengraph-image');
    const a = (await enOg.default()) as unknown as { init: { width: number; fonts: unknown[] } };
    const b = (await viOg.default()) as unknown as { init: { width: number } };
    expect(a.init.width).toBe(1200);
    expect(a.init.fonts).toHaveLength(3);
    expect(b.init.width).toBe(1200);
    expect(enOg.alt).toContain('Solo Tube');
    expect(viOg.contentType).toBe('image/png');
  });
});
