import { render, screen, within } from '@testing-library/react';
import { renderToStaticMarkup } from 'react-dom/server';
import { en, vi as viCopy } from '@/content/landing';
import { Footer } from './Footer';
import { Hero } from './Hero';
import { LandingPage, landingJsonLd, landingMetadata } from './LandingPage';
import { LegalPage } from './LegalPage';
import { NotFoundView } from './NotFoundView';
import { PageShell } from './PageShell';
import { RootShell } from './RootShell';
import { Download, Library } from './Sections';
import { ClipsShot, PhoneShot } from './PhoneShots';
import { WatchShot } from './Shots';

describe('LandingPage', () => {
  it('renders every section in English', async () => {
    render(await LandingPage({ locale: 'en' }));
    expect(screen.getByRole('heading', { level: 1 })).toHaveTextContent(en.hero.title);
    for (const id of ['features', 'how', 'levels', 'pricing', 'faq', 'download']) expect(document.getElementById(id)).toBeInTheDocument();
    // library numbers come from the data
    const lib = screen.getByRole('heading', { name: en.library.kicker }).closest('section')!;
    expect(lib).toHaveTextContent('2,095');
    expect(lib).toHaveTextContent('1,858');
    expect(lib).toHaveTextContent('December 2026');
    // the download card: the Watch phone on desktop, the Clips phone on phones
    expect(screen.getByRole('img', { name: en.download.phoneAlt })).toBeInTheDocument();
    expect(screen.getByRole('img', { name: en.download.clipsAlt, hidden: true })).toBeInTheDocument();
    // site-wide links only exist in English: no "(in English)" marker here
    expect(screen.getByRole('link', { name: en.footer.links.privacy })).not.toHaveAttribute('hreflang');
    // both plans, the 12-month plan picked
    expect(screen.getByRole('radio', { name: /12 months/ })).toBeChecked();
    expect(screen.getByRole('radio', { name: /6 months/ })).not.toBeChecked();
    // the first FAQ answer is open
    const faq = document.querySelectorAll('#faq details');
    expect(faq[0]).toHaveAttribute('open');
    expect(faq[1]).not.toHaveAttribute('open');
    // two notify forms (pricing + download), store badges say coming soon
    expect(screen.getAllByRole('button', { name: en.notify.submit })).toHaveLength(2);
    expect(screen.getByLabelText(`App Store: ${en.download.soon}`)).toBeInTheDocument();
    // product shots are pictures with a description
    expect(screen.getByRole('img', { name: en.hero.shotAlt })).toBeInTheDocument();
    expect(screen.getByRole('img', { name: en.hero.phoneAlt, hidden: true })).toBeInTheDocument(); // shown on phones
    expect(document.querySelector('script[type="application/ld+json"]')!.innerHTML).toContain('"WebApplication"');
  });

  it('renders the Vietnamese page without the English subtitle line', async () => {
    render(await LandingPage({ locale: 'vi' }));
    expect(screen.getByRole('heading', { level: 1 })).toHaveTextContent(viCopy.hero.title);
    expect(document.querySelector('.dispVi')).toBeNull();
    expect(screen.getAllByText('Câu 11 / 171').length).toBeGreaterThan(0);
    // Vietnamese number grouping
    const lib = screen.getByRole('heading', { name: viCopy.library.kicker }).closest('section')!;
    expect(lib).toHaveTextContent('2.095');
    // English-only pages are labelled as such
    expect(screen.getByRole('link', { name: new RegExp(`^${viCopy.footer.links.privacy}\\s\\(tiếng\\sAnh\\)$`) })).toHaveAttribute('hreflang', 'en');
  });

  it('builds metadata and JSON-LD per language', () => {
    expect(landingMetadata('en')).toMatchObject({ alternates: { canonical: '/' }, title: { absolute: en.meta.title } });
    // the page's openGraph keeps the site-wide fields
    expect(landingMetadata('vi').openGraph).toMatchObject({ siteName: 'Solo Tube', type: 'website', locale: 'vi_VN', url: '/vi' });
    expect(landingMetadata('vi')).toMatchObject({ alternates: { canonical: '/vi', languages: { vi: '/vi', en: '/' } } });
    expect(landingJsonLd('vi')).toMatchObject({ inLanguage: 'vi', offers: { price: '0' } });
  });
});

describe('sections', () => {
  it('library is left out when there is no library data', () => {
    const { container } = render(<Library t={en} stats={{ videos: 0, clips: 0, lines: 0, words: 0, exportedAt: '' }} />);
    expect(container).toBeEmptyDOMElement();
  });

  it('library hides the note when the export date is unknown', () => {
    render(<Library t={en} stats={{ videos: 1, clips: 2, lines: 3, words: 4, exportedAt: '' }} />);
    expect(screen.queryByText(/Counted from/)).not.toBeInTheDocument();
  });

  it('download links the stores once they are live', () => {
    render(<Download t={en} apiBase="" stores={{ ios: 'https://apps.apple.com/x', android: 'https://play.google.com/x' }} />);
    expect(screen.getByRole('link', { name: /App Store/ })).toHaveAttribute('href', 'https://apps.apple.com/x');
    expect(screen.getByRole('link', { name: /Google Play/ })).toHaveTextContent('Get it on');
    expect(screen.getByRole('link', { name: /App Store/ })).toHaveTextContent('Download on the');
  });

  it('the hero "Notify me" puts the cursor in the download email field', async () => {
    render(
      <>
        <Hero t={en} appBase="https://app.test" />
        <Download t={en} apiBase="" stores={{ ios: '', android: '' }} />
      </>,
    );
    const jump = screen.getByRole('link', { name: en.hero.notify });
    expect(jump).toHaveAttribute('href', '#download');
    const scroll = vi.fn();
    const orig = Element.prototype.scrollIntoView;
    Element.prototype.scrollIntoView = scroll;
    const ev = new MouseEvent('click', { bubbles: true, cancelable: true });
    jump.dispatchEvent(ev);
    // no fragment navigation (it would take the focus away again): pushState + scroll instead
    expect(ev.defaultPrevented).toBe(true);
    expect(window.location.hash).toBe('#download');
    expect(scroll).toHaveBeenCalledOnce();
    expect(document.getElementById('download-email')).toHaveFocus();
    // a second tap does not add another history entry
    const len = window.history.length;
    jump.click();
    expect(window.history.length).toBe(len);
    window.history.replaceState(null, '', '/');
    Element.prototype.scrollIntoView = orig;
  });

  it('the hero "Notify me" still jumps when the field is missing', () => {
    render(<Hero t={en} appBase="https://app.test" />);
    const ev = new MouseEvent('click', { bubbles: true, cancelable: true });
    screen.getByRole('link', { name: en.hero.notify }).dispatchEvent(ev);
    expect(ev.defaultPrevented).toBe(false); // the plain #download jump
  });

  it('hero survives an app URL that is not a URL', () => {
    render(<Hero t={en} appBase="not a url" />);
    expect(screen.getByRole('link', { name: /Open Solo Tube/ })).toHaveAttribute('href', 'not a url');
    expect(document.querySelector('.url')).toHaveTextContent('not a url/watch');
  });

  it('footer points the Vietnamese page anchors at /vi', () => {
    render(<Footer t={viCopy} appBase="https://app.test" supportEmail="a@b.co" />);
    expect(screen.getByRole('link', { name: viCopy.footer.links.pricing })).toHaveAttribute('href', '/vi#pricing');
    expect(screen.getByRole('link', { name: viCopy.footer.links.contact })).toHaveAttribute('href', 'mailto:a@b.co');
  });

  it('footer points the English page anchors at /', () => {
    render(<Footer t={en} appBase="https://app.test" supportEmail="a@b.co" />);
    expect(screen.getByRole('link', { name: en.footer.links.faq })).toHaveAttribute('href', '/#faq');
  });

  it('shots render framed and unframed phones', () => {
    const { container } = render(
      <>
        <PhoneShot t={en} alt="framed" />
        <PhoneShot t={en} alt="bare" framed={false} />
        <WatchShot t={en} alt="watch" host="app.test" />
      </>,
    );
    expect(container.querySelector('.phone .screen.dark')).toBeInTheDocument();
    // the bare phone (hero) follows the page theme
    expect(container.querySelector('.bare .screen:not(.dark)')).toBeInTheDocument();
    expect(within(screen.getByRole('img', { name: 'watch' })).queryAllByRole('button')).toHaveLength(0);
    expect(screen.getByRole('img', { name: 'framed' })).toHaveTextContent('B1 word');
    expect(screen.getByRole('img', { name: 'framed' })).toHaveTextContent('noun · plural of resource');
  });

  it('shots are fully Vietnamese on the Vietnamese page', () => {
    render(
      <>
        <PhoneShot t={viCopy} alt="phone" />
        <WatchShot t={viCopy} alt="watch" host="app.test" />
      </>,
    );
    for (const name of ['phone', 'watch']) {
      const shot = screen.getByRole('img', { name });
      expect(shot).toHaveTextContent('Từ B1');
      expect(shot).toHaveTextContent('danh từ · số nhiều của resource');
      expect(shot).not.toHaveTextContent('B1 word');
    }
    expect(screen.getByRole('img', { name: 'phone' })).toHaveTextContent('Theo dõi');
  });

  it('the Clips phone shot shows a playing clip, its buttons and the tab bar', () => {
    render(<ClipsShot t={viCopy} alt="clips" />);
    const shot = screen.getByRole('img', { name: 'clips' });
    expect(shot).toHaveTextContent('It will seem completely impossible.');
    expect(shot).toHaveTextContent('0:08 / 0:37');
    expect(shot).toHaveTextContent('TIẾP THEO · vuốt lên');
    expect(shot.querySelector('.navOn')).toHaveTextContent('Clip');
    expect(shot.querySelector('.chipOn')).toHaveTextContent('Cho bạn');
    expect(shot.querySelector('.wSaved')).toHaveTextContent('impossible');
    expect(within(shot).queryAllByRole('button')).toHaveLength(0);
  });
});

describe('shells', () => {
  it('RootShell sets the language and dark theme before paint', () => {
    const html = renderToStaticMarkup(<RootShell lang="vi">x</RootShell>);
    expect(html).toContain('lang="vi"');
    expect(html).toContain('t-dark');
    expect(html).toContain('solotube.theme');
    expect(html).toContain('theme-color');
  });

  it('PageShell wraps content in nav, main and footer', () => {
    render(<PageShell locale="vi">hello</PageShell>);
    expect(screen.getByRole('main')).toHaveTextContent('hello');
    expect(screen.getByRole('contentinfo')).toHaveTextContent(viCopy.footer.tagline);
  });

  it('PageShell defaults to English', () => {
    render(<PageShell>hi</PageShell>);
    expect(screen.getByRole('contentinfo')).toHaveTextContent(en.footer.tagline);
  });

  it('NotFoundView offers a way home', () => {
    render(<NotFoundView />);
    expect(screen.getByRole('heading', { name: /isn’t here/ })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Go to the homepage' })).toHaveAttribute('href', '/');
  });

  it('LegalPage shows the date, intro and table of contents', () => {
    render(
      <LegalPage eyebrow="Legal" title="Privacy" intro={<p>intro</p>} toc={[{ id: 'a', label: 'A' }]}>
        body
      </LegalPage>,
    );
    expect(screen.getByText(/Last updated/)).toBeInTheDocument();
    expect(screen.getByRole('navigation', { name: 'On this page' })).toBeInTheDocument();
    expect(screen.getByText('intro')).toBeInTheDocument();
  });

  it('LegalPage without extras', () => {
    render(
      <LegalPage eyebrow="Legal" title="Plain" updated={null}>
        body
      </LegalPage>,
    );
    expect(screen.queryByText(/Last updated/)).not.toBeInTheDocument();
    expect(screen.queryByRole('navigation', { name: 'On this page' })).not.toBeInTheDocument();
  });
});
