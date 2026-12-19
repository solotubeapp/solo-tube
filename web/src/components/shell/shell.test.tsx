import { act, fireEvent, screen, within } from '@testing-library/react';
import { addWatched, toggleIn, toggleWord } from '@/lib/store/learner';
import { learnerStore, resetLearnerStoreForTests } from '@/lib/store/store';
import { LIB } from '@/test/fixtures';
import { mockMedia, renderPage, router } from '@/test/render';
import { AppShell } from './AppShell';

afterEach(() => {
  resetLearnerStoreForTests();
  localStorage.clear();
});

const shell = (o: Partial<Parameters<typeof AppShell>[0]> = {}) => (
  <AppShell active="home" channels={LIB.channels} {...o}>
    <p>content</p>
  </AppShell>
);

describe('AppShell', () => {
  it('renders the top bar, sidebar, bottom nav and content', () => {
    const { container } = renderPage(shell());
    expect(screen.getByText('content')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Skip to content' })).toHaveAttribute('href', '#main');
    const side = screen.getAllByRole('complementary', { name: 'Main' })[0]!;
    expect(side.querySelector('a[href="/"]')).toHaveAttribute('aria-current', 'page');
    expect(within(side).getByText('Solo Tube Premium').closest('a')).toHaveAttribute('href', '/premium');
    expect(screen.getByRole('navigation', { hidden: true }).querySelector('a[href="/"]')).toHaveAttribute('aria-current', 'page');
    expect(container.querySelector('.watchMode')).toBeNull();
    // No streak yet, no due badge, no followed channels.
    expect(screen.queryByRole('img', { name: /streak/ })).not.toBeInTheDocument();
    expect(screen.queryByText(/due/)).not.toBeInTheDocument();
  });

  it('the logo loads Home afresh when already on Home, and goes Home elsewhere', () => {
    const quiet = vi.spyOn(console, 'error').mockImplementation(() => {});
    const scroll = vi.spyOn(window, 'scrollTo').mockImplementation(() => {});
    renderPage(shell());
    const [logo] = screen.getAllByRole('link', { name: 'Solo Tube' });
    // jsdom can't reload: the click is not followed as a plain link (prevented).
    expect(fireEvent.click(logo!)).toBe(false);
    expect(scroll).toHaveBeenCalledWith(0, 0);
    renderPage(shell({ active: 'words' }));
    const other = screen.getAllByRole('link', { name: 'Solo Tube' }).at(-1)!;
    expect(other).toHaveAttribute('href', '/');
    scroll.mockClear();
    fireEvent.click(other);
    expect(scroll).not.toHaveBeenCalled();
    quiet.mockRestore();
    scroll.mockRestore();
  });

  it('shows the streak, words due and followed channels', () => {
    learnerStore().update((s) => addWatched(s, 90, Date.now()));
    learnerStore().update((s) => toggleWord(s, { lemma: 'a', word: 'a', videoId: 'v', t: 0, en: '', vi: '' }, Date.now()).state);
    learnerStore().update((s) => toggleIn(s, 'follows', 'ch2'));
    renderPage(shell({ active: 'premium', mode: 'watch' }));
    expect(screen.getAllByRole('img', { name: '1-day streak', hidden: true })).toHaveLength(2);
    expect(screen.getByText('1 due')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: /Channel Two/, hidden: true })).toHaveAttribute('href', '/channel/ch2');
    expect(screen.queryByText('Solo Tube Premium')).not.toBeInTheDocument();
    expect(document.querySelector('.watchMode')).not.toBeNull();
  });

  it('focus pages: phones get a close button and no tab bar', () => {
    const { container } = renderPage(shell({ active: 'premium', focus: true }));
    expect(container.querySelector('.focus')).not.toBeNull();
    const close = screen.getByRole('button', { name: 'Close', hidden: true });
    const len = vi.spyOn(window.history, 'length', 'get').mockReturnValue(1);
    fireEvent.click(close);
    expect(router().push).toHaveBeenCalledWith('/');
    len.mockReturnValue(3);
    fireEvent.click(close);
    expect(router().back).toHaveBeenCalled();
    len.mockRestore();
  });

  it('folds the sidebar on wide screens and opens the drawer elsewhere', () => {
    const m = mockMedia((q) => q === '(min-width: 1300px)');
    const { container } = renderPage(shell());
    fireEvent.click(screen.getByRole('button', { name: 'Open menu' }));
    expect(container.querySelector('.collapsed')).not.toBeNull();
    fireEvent.click(screen.getByRole('button', { name: 'Open menu' }));
    expect(container.querySelector('.collapsed')).toBeNull();
    m.change(() => false);
    fireEvent.click(screen.getByRole('button', { name: 'Open menu' }));
    const drawer = screen.getByRole('dialog', { name: 'Menu' });
    fireEvent.click(drawer.querySelector('a[href="/clips"]')!);
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Open menu' }));
    fireEvent.click(screen.getByRole('button', { name: 'Close menu' }));
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Open menu' }));
    fireEvent.keyDown(document, { key: 'Escape' });
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
    m.restore();
  });

  it('watch mode always opens the drawer', () => {
    const m = mockMedia(() => true);
    renderPage(shell({ mode: 'watch' }));
    fireEvent.click(screen.getByRole('button', { name: 'Open menu' }));
    expect(screen.getByRole('dialog', { name: 'Menu' })).toBeInTheDocument();
    m.restore();
  });

  it('searches from the top bar and the phone search', () => {
    renderPage(shell({ query: 'old' }), { locale: 'vi' });
    const box = screen.getAllByRole('searchbox')[0]!;
    expect(box).toHaveValue('old');
    fireEvent.change(box, { target: { value: '   ' } });
    fireEvent.submit(box.closest('form')!);
    expect(router().push).not.toHaveBeenCalled();
    fireEvent.change(box, { target: { value: ' Singapore rich ' } });
    fireEvent.click(screen.getAllByRole('button', { name: 'Tìm kiếm' })[0]!);
    expect(router().push).toHaveBeenCalledWith('/vi/search?q=Singapore%20rich');
    // Phone: the search button opens a full-width search.
    const open = screen.getAllByRole('button', { name: 'Tìm kiếm', hidden: true }).find((b) => b.getAttribute('type') === 'button')!;
    fireEvent.click(open);
    const dlg = screen.getByRole('dialog', { name: 'Tìm kiếm' });
    fireEvent.click(within(dlg).getByRole('button', { name: 'Quay lại' }));
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
    fireEvent.click(open);
    fireEvent.keyDown(document, { key: 'Escape' });
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
    fireEvent.click(open);
    const input = within(screen.getByRole('dialog')).getByRole('searchbox');
    expect(input).toHaveFocus();
    fireEvent.change(input, { target: { value: 'tax' } });
    fireEvent.submit(input.closest('form')!);
    expect(router().push).toHaveBeenLastCalledWith('/vi/search?q=tax');
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
  });

  it('opens the sign-in card with disabled providers and legal links', () => {
    renderPage(shell());
    fireEvent.click(screen.getAllByRole('button', { name: 'Sign in' })[0]!);
    const dlg = screen.getByRole('dialog', { name: 'Sign in to Solo Tube' });
    expect(within(dlg).getByRole('button', { name: /Google/ })).toBeDisabled();
    expect(within(dlg).getByRole('link', { name: 'Terms' })).toHaveAttribute('href', 'https://solotube-landing.web.app/terms');
    expect(within(dlg).getByRole('note')).toHaveTextContent(/stays in this browser/);
    fireEvent.click(within(dlg).getByRole('button', { name: 'Close' }));
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
    act(() => void 0);
  });
});

describe('AppShell on the Search page', () => {
  it('puts Back and the search box in the phone top bar', () => {
    renderPage(shell({ searchPage: true, query: 'tiny' }));
    const boxes = screen.getAllByRole('searchbox', { hidden: true });
    expect(boxes.map((b) => (b as HTMLInputElement).value)).toEqual(['tiny', 'tiny']);
    fireEvent.click(screen.getByRole('button', { name: 'Back', hidden: true }));
    expect(router().back).toHaveBeenCalled();
  });
});
