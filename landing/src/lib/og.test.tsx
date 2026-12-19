import { renderToStaticMarkup } from 'react-dom/server';
import type { ReactElement } from 'react';

vi.mock('next/og', () => ({
  ImageResponse: class {
    constructor(public element: ReactElement) {}
  },
}));

const markup = async (props: Parameters<typeof import('./og').ogCard>[0]) => {
  const { ogCard } = await import('./og');
  const r = (await ogCard(props)) as unknown as { element: ReactElement };
  return renderToStaticMarkup(r.element);
};

describe('ogCard', () => {
  afterEach(() => {
    vi.unstubAllEnvs();
    vi.resetModules();
  });

  it('draws every optional part', async () => {
    const html = await markup({ eyebrow: 'E', title: 'T'.repeat(80), subtitle: 'S', badge: 'B2', en: 'hello', vi: 'xin chào' });
    expect(html).toContain('B2');
    expect(html).toContain('xin chào');
    expect(html).toContain('font-size:54px');
  });

  it('draws caption bars when there is no caption, and sizes titles', async () => {
    expect(await markup({ title: 'x'.repeat(50) })).toContain('font-size:64px');
    const short = await markup({ title: 'Hi', en: 'only english' });
    expect(short).toContain('font-size:76px');
    expect(short).not.toContain('F2D06B;font-size:28px');
    expect(await markup({ title: 'Hi' })).toContain('width:300px');
  });

  it('shows the site host, or the name when the base is not a URL', async () => {
    vi.stubEnv('SITE_BASE', 'https://watchsolotube.com');
    vi.resetModules();
    expect(await markup({ title: 'Hi' })).toContain('watchsolotube.com');
    vi.stubEnv('SITE_BASE', 'nonsense');
    vi.resetModules();
    expect(await markup({ title: 'Hi' })).toContain('>Solo Tube<');
  });
});
