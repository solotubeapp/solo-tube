import { NotFoundView } from '@/components/NotFoundView';
import { cleanup, render, screen } from '@testing-library/react';
import type { ReactElement } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { installFakeYt } from '@/test/fake-yt';
import EnLayout, { metadata as enMeta } from './(en)/layout';
import Home from './(en)/page';
import Watch, { generateMetadata, generateStaticParams } from './(en)/watch/[id]/page';
import ViLayout, { metadata as viMeta } from './(vi)/vi/layout';
import HomeVi, { metadata as homeViMeta } from './(vi)/vi/page';
import WatchVi, { generateMetadata as generateMetadataVi } from './(vi)/vi/watch/[id]/page';
import GlobalNotFound, { metadata as notFoundMeta } from './global-not-found';
import Search, { metadata as searchMeta } from './(en)/search/page';
import Channel, { generateMetadata as channelMeta, generateStaticParams as channelParams } from './(en)/channel/[id]/page';
import ChannelVi, { generateMetadata as channelMetaVi } from './(vi)/vi/channel/[id]/page';
import SearchVi, { metadata as searchViMeta } from './(vi)/vi/search/page';
import Clips, { generateMetadata as clipsMeta } from './(en)/clips/page';
import ClipsVi, { generateMetadata as clipsMetaVi } from './(vi)/vi/clips/page';
import ClipPage, { generateMetadata as clipMeta, generateStaticParams as clipParams } from './(en)/clips/[id]/page';
import ClipPageVi, { generateMetadata as clipMetaVi } from './(vi)/vi/clips/[id]/page';
import Words, { metadata as wordsMeta } from './(en)/words/page';
import WordsVi, { metadata as wordsMetaVi } from './(vi)/vi/words/page';
import Review, { metadata as reviewMeta } from './(en)/words/review/page';
import ReviewVi, { metadata as reviewMetaVi } from './(vi)/vi/words/review/page';
import Dictation, { metadata as dictationMeta } from './(en)/words/dictation/page';
import DictationVi, { metadata as dictationMetaVi } from './(vi)/vi/words/dictation/page';
import Premium, { metadata as premiumMeta } from './(en)/premium/page';
import PremiumVi, { metadata as premiumMetaVi } from './(vi)/vi/premium/page';
import LibraryPage, { metadata as libraryMeta } from './(en)/library/page';
import LibraryPageVi, { metadata as libraryMetaVi } from './(vi)/vi/library/page';
import HistoryPage, { metadata as historyMeta } from './(en)/history/page';
import HistoryPageVi, { metadata as historyMetaVi } from './(vi)/vi/history/page';
import SavedPage, { metadata as savedMeta } from './(en)/saved/page';
import SavedPageVi, { metadata as savedMetaVi } from './(vi)/vi/saved/page';
import FollowingPage, { metadata as followingMeta } from './(en)/following/page';
import FollowingPageVi, { metadata as followingMetaVi } from './(vi)/vi/following/page';
import SettingsPage, { metadata as settingsMeta } from './(en)/settings/page';
import SettingsPageVi, { metadata as settingsMetaVi } from './(vi)/vi/settings/page';

/** Pages return async server components; resolve them the way React would. */
async function resolve(el: ReactElement | Promise<ReactElement>): Promise<ReactElement> {
  const e = await el;
  // Only server components (async functions) are called; client components render normally.
  if (typeof e.type !== 'function' || e.type.constructor.name !== 'AsyncFunction') return e;
  return resolve((e.type as (p: unknown) => ReactElement | Promise<ReactElement>)(e.props));
}

const ID = 'FbSNfj2S6Pw';
const params = (id: string) => ({ params: Promise.resolve({ id }) });

describe('app routes', () => {
  it('renders Home in both languages', async () => {
    const { unmount, container } = render(<>{await resolve(Home())}</>);
    expect(screen.getAllByRole('link', { name: /5 Essential Tips/ }).length).toBeGreaterThan(0);
    // The English home sends someone who picked Vietnamese back to /vi before it paints.
    expect(container.querySelector('script')?.textContent).toContain("'st.lang'");
    unmount();
    render(await resolve(HomeVi()));
    expect(homeViMeta.title).toEqual({ absolute: expect.stringContaining('Học tiếng Anh') });
  });

  it('pre-renders every library video as a watch page, with metadata', async () => {
    expect(await generateStaticParams()).toContainEqual({ id: ID });
    const en = await generateMetadata(params(ID));
    expect(en.alternates).toMatchObject({ canonical: `/watch/${ID}`, languages: { vi: `/vi/watch/${ID}` } });
    expect(en.openGraph).toMatchObject({ url: `/watch/${ID}`, images: [{ url: `https://i.ytimg.com/vi/${ID}/hqdefault.jpg` }] });
    const vi = await generateMetadataVi(params(ID));
    expect(vi.alternates).toMatchObject({ canonical: `/vi/watch/${ID}` });
    expect(await generateMetadata(params('AAAAAAAAAAA'))).toMatchObject({ robots: { index: false } });
  });

  it('renders a watch page with its structured data, and 404s an unknown video', async () => {
    const uninstall = installFakeYt();
    const { container, unmount } = render(await resolve(Watch(params(ID))));
    expect(screen.getByRole('heading', { level: 1 })).toHaveTextContent('5 Essential Tips');
    expect(container.querySelector('script[type="application/ld+json"]')!.textContent).toContain('"@type":"VideoObject"');
    unmount();
    render(await resolve(WatchVi(params(ID))));
    await expect(resolve(Watch(params('AAAAAAAAAAA')))).rejects.toThrow();
    uninstall();
  });

  it('renders the Search page, never indexed', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn(() => new Promise(() => {})),
    );
    const { unmount } = render(<>{await resolve(Search())}</>);
    expect(screen.getByRole('heading', { level: 1, name: 'Search Solo Tube' })).toBeInTheDocument();
    unmount();
    render(<>{await resolve(SearchVi())}</>);
    expect(searchMeta).toEqual({ title: 'Search', robots: { index: false, follow: true } });
    expect(searchViMeta.title).toBe('Tìm kiếm');
    vi.unstubAllGlobals();
  });

  it('pre-renders channel pages with metadata, and 404s an unknown channel', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn(() => new Promise(() => {})),
    );
    const CH = 'UCoOae5nYA7VqaXzerajD0lg';
    expect(await channelParams()).toContainEqual({ id: CH });
    expect(await channelMeta(params(CH))).toMatchObject({ title: 'Ali Abdaal', alternates: { canonical: `/channel/${CH}` } });
    expect(await channelMetaVi(params(CH))).toMatchObject({ alternates: { canonical: `/vi/channel/${CH}` } });
    expect(await channelMeta(params('nope'))).toMatchObject({ robots: { index: false } });
    const { unmount } = render(await resolve(Channel(params(CH))));
    expect(screen.getByRole('heading', { level: 1, name: 'Ali Abdaal' })).toBeInTheDocument();
    unmount();
    render(await resolve(ChannelVi(params(CH))));
    await expect(resolve(Channel(params('nope')))).rejects.toThrow();
    vi.unstubAllGlobals();
  });

  it('renders Clips and pre-renders every clip, with metadata', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn(() => new Promise(() => {})),
    );
    const uninstall = installFakeYt();
    expect(await clipsMeta()).toMatchObject({ title: 'Clips', alternates: { canonical: '/clips' } });
    expect(await clipsMetaVi()).toMatchObject({ title: 'Clip', alternates: { canonical: '/vi/clips' } });
    const { id } = (await clipParams())[0]!;
    expect(await clipMeta(params(id))).toMatchObject({ alternates: { canonical: `/clips/${id}` }, description: expect.stringContaining(' · ') });
    expect(await clipMetaVi(params(id))).toMatchObject({ alternates: { canonical: `/vi/clips/${id}` } });
    expect(await clipMeta(params('nope'))).toMatchObject({ title: 'Clip not found', robots: { index: false } });
    let r = render(<>{await resolve(Clips())}</>);
    expect(screen.getByRole('heading', { level: 1 })).toBeInTheDocument();
    r.unmount();
    r = render(<>{await resolve(ClipsVi())}</>);
    r.unmount();
    r = render(await resolve(ClipPage(params(id))));
    expect(screen.getAllByText(/\d+ sentences/)[0]).not.toHaveTextContent(/^0 sentences/);
    r.unmount();
    render(await resolve(ClipPageVi(params(id))));
    await expect(resolve(ClipPage(params('nope')))).rejects.toThrow();
    uninstall();
    vi.unstubAllGlobals();
  });

  it('renders Words and the review session, never indexed', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn(() => new Promise(() => {})),
    );
    for (const m of [wordsMeta, wordsMetaVi, reviewMeta, reviewMetaVi, dictationMeta, dictationMetaVi]) expect(m.robots).toMatchObject({ index: false });
    expect(wordsMeta.title).toBe('Words');
    expect(dictationMeta).toMatchObject({ title: 'Dictation', description: expect.stringContaining('Listen') });
    expect(dictationMetaVi.title).toBe('Nghe chép');
    for (const P of [Words, WordsVi, Review, ReviewVi, Dictation, DictationVi]) render(await resolve(P())).unmount();
    vi.unstubAllGlobals();
  });

  it('renders Premium in both languages', async () => {
    vi.stubGlobal(
      'IntersectionObserver',
      class {
        observe() {}
        unobserve() {}
        disconnect() {}
      },
    );
    expect(premiumMeta).toMatchObject({ title: 'Premium', alternates: { canonical: '/premium' } });
    expect(premiumMetaVi).toMatchObject({ alternates: { canonical: '/vi/premium' } });
    render(await resolve(PremiumVi())).unmount();
    render(await resolve(Premium()));
    expect(screen.getByRole('heading', { level: 1, name: 'Understand every word you hear' })).toBeInTheDocument();
    cleanup();
    vi.unstubAllGlobals();
  });

  it('renders the library pages and Settings, never indexed', async () => {
    const metas = [
      libraryMeta,
      libraryMetaVi,
      historyMeta,
      historyMetaVi,
      savedMeta,
      savedMetaVi,
      followingMeta,
      followingMetaVi,
      settingsMeta,
      settingsMetaVi,
    ];
    for (const m of metas) expect(m.robots).toMatchObject({ index: false });
    expect([libraryMeta.title, historyMeta.title, savedMeta.title, followingMeta.title, settingsMeta.title]).toEqual([
      'Library',
      'History',
      'Saved',
      'Following',
      'Settings',
    ]);
    expect(settingsMetaVi.title).toBe('Cài đặt');
    for (const P of [
      LibraryPage,
      LibraryPageVi,
      HistoryPage,
      HistoryPageVi,
      SavedPage,
      SavedPageVi,
      FollowingPage,
      FollowingPageVi,
      SettingsPage,
      SettingsPageVi,
    ]) {
      render(await resolve(P())).unmount();
    }
  });

  it('layouts set the document language and Open Graph locale', () => {
    expect(renderToStaticMarkup(<EnLayout>x</EnLayout>)).toContain('lang="en"');
    expect(renderToStaticMarkup(<ViLayout>x</ViLayout>)).toContain('lang="vi"');
    expect(enMeta.openGraph).toMatchObject({ locale: 'en_US' });
    expect(viMeta.openGraph).toMatchObject({ locale: 'vi_VN' });
  });

  it('has one 404 page for both languages', () => {
    const html = renderToStaticMarkup(<GlobalNotFound />);
    expect(html).toContain('This page isn’t on Solo Tube');
    expect(html).toContain('href="/vi"');
    expect(notFoundMeta.robots).toEqual({ index: false });
  });

  it('shows the 404 page in Vietnamese under /vi', () => {
    window.history.replaceState(null, '', '/vi/khong-co');
    const vi = render(<NotFoundView />);
    expect(screen.getByRole('heading', { level: 1 })).toHaveTextContent('Trang này không có trên Solo Tube');
    expect(screen.getAllByRole('link')[0]).toHaveAttribute('href', '/vi');
    expect(document.documentElement.lang).toBe('vi');
    vi.unmount();
    window.history.replaceState(null, '', '/nope');
    render(<NotFoundView />);
    expect(screen.getAllByRole('link')[0]).toHaveAttribute('href', '/');
    expect(document.documentElement.lang).toBe('en');
    window.history.replaceState(null, '', '/');
  });
});
