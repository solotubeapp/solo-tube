import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { en, vi as viCopy } from '@/content/landing';
import { AudioChip } from './AudioChip';
import { LangSwitch, Nav, pageNav, trapTab } from './Nav';
import { NotifyForm } from './NotifyForm';
import { Pointer } from './Pointer';
import { ThemeToggle } from './ThemeToggle';

afterEach(() => {
  document.documentElement.className = '';
  localStorage.clear();
  vi.unstubAllGlobals();
});

describe('Pointer', () => {
  it('renders mouse and touch wording for CSS to pick', () => {
    const { container } = render(<Pointer text={{ mouse: 'Click', touch: 'Tap' }} />);
    expect(container.querySelector('.pt-mouse')).toHaveTextContent('Click');
    expect(container.querySelector('.pt-touch')).toHaveTextContent('Tap');
  });
});

describe('ThemeToggle', () => {
  it('flips the theme and labels the next one', async () => {
    document.documentElement.className = 't-dark';
    render(<ThemeToggle toDark="Dark" toLight="Light" />);
    const btn = screen.getByRole('button', { name: 'Light' });
    await userEvent.click(btn);
    expect(document.documentElement).toHaveClass('t-light');
    expect(localStorage.getItem('solotube.theme')).toBe('light');
    await userEvent.click(screen.getByRole('button', { name: 'Dark' }));
    expect(document.documentElement).toHaveClass('t-dark');
  });

  it('starts from the theme already on the page', () => {
    document.documentElement.className = 't-light';
    render(<ThemeToggle toDark="Dark" toLight="Light" className="x" />);
    expect(screen.getByRole('button', { name: 'Dark' })).toHaveClass('x');
  });
});

describe('NotifyForm', () => {
  const setup = (apiBase = 'https://api.test', dark = false) =>
    render(<NotifyForm t={en.notify} locale="en" source="pricing" apiBase={apiBase} dark={dark} className="extra" />);

  it('validates before sending', async () => {
    const f = vi.fn();
    vi.stubGlobal('fetch', f);
    setup();
    await userEvent.type(screen.getByLabelText('Email address'), 'nope');
    await userEvent.click(screen.getByRole('button', { name: en.notify.submit }));
    expect(await screen.findByText(en.notify.invalid)).toBeInTheDocument();
    expect(screen.getByLabelText('Email address')).toHaveAttribute('aria-invalid', 'true');
    expect(screen.getByLabelText('Email address')).toHaveFocus(); // back in the field to fix it
    expect(f).not.toHaveBeenCalled();
    // typing again clears the error
    await userEvent.type(screen.getByLabelText('Email address'), 'x');
    expect(screen.queryByText(en.notify.invalid)).not.toBeInTheDocument();
  });

  it('sends, shows thanks and clears the field', async () => {
    let resolve: (v: unknown) => void = () => {};
    vi.stubGlobal('fetch', vi.fn(() => new Promise((r) => (resolve = r))));
    setup();
    await userEvent.type(screen.getByLabelText('Email address'), 'a@b.co');
    await userEvent.click(screen.getByRole('button', { name: en.notify.submit }));
    const busy = screen.getByRole('button', { name: en.notify.sending });
    expect(busy).toBeDisabled();
    fireEvent.submit(busy.closest('form')!); // ignored while busy
    await act(async () => resolve({ ok: true, status: 204 }));
    expect(await screen.findByText(en.notify.done)).toHaveClass('notifyOk');
    expect(screen.getByLabelText('Email address')).toHaveValue('');
    // typing after success keeps the thanks
    await userEvent.type(screen.getByLabelText('Email address'), 'b');
    expect(screen.getByText(en.notify.done)).toBeInTheDocument();
  });

  it('tells preview visitors nothing was sent', async () => {
    setup('', true);
    await userEvent.type(screen.getByLabelText('Email address'), 'a@b.co');
    await userEvent.click(screen.getByRole('button', { name: en.notify.submit }));
    expect(await screen.findByText(en.notify.preview)).toHaveClass('notifyInfo');
    expect(screen.getByRole('button', { name: en.notify.submit })).toHaveClass('lightBtn');
  });
});

describe('AudioChip', () => {
  class FakeAudio {
    static all: FakeAudio[] = [];
    currentTime = 5;
    onended: (() => void) | null = null;
    onpause: (() => void) | null = null;
    play = vi.fn(() => Promise.resolve());
    pause = vi.fn(() => this.onpause?.());
    constructor(public src: string) {
      FakeAudio.all.push(this);
    }
  }
  beforeEach(() => {
    FakeAudio.all = [];
    vi.stubGlobal('Audio', FakeAudio);
  });

  it('plays, shows pressed, and resets when done', async () => {
    const { unmount } = render(
      <AudioChip src="/a.mp3" label="US location" className="aud">
        US
      </AudioChip>,
    );
    const btn = screen.getByRole('button', { name: 'US location' });
    await userEvent.click(btn);
    const a = FakeAudio.all[0]!;
    expect(a.src).toBe('/a.mp3');
    expect(a.currentTime).toBe(0);
    expect(btn).toHaveAttribute('aria-pressed', 'true');
    act(() => a.onended?.());
    expect(btn).toHaveAttribute('aria-pressed', 'false');
    await userEvent.click(btn); // reuses the element
    expect(FakeAudio.all).toHaveLength(1);
    unmount();
    expect(a.pause).toHaveBeenCalled();
  });

  it('stops another clip and recovers from a blocked play()', async () => {
    render(
      <>
        <AudioChip src="/1.mp3" label="one">
          1
        </AudioChip>
        <AudioChip src="/2.mp3" label="two">
          2
        </AudioChip>
      </>,
    );
    await userEvent.click(screen.getByRole('button', { name: 'one' }));
    const first = FakeAudio.all[0]!;
    await userEvent.click(screen.getByRole('button', { name: 'two' }));
    expect(first.pause).toHaveBeenCalled();
    const second = FakeAudio.all[1]!;
    second.play.mockImplementationOnce(() => Promise.reject(new Error('NotAllowed')));
    await userEvent.click(screen.getByRole('button', { name: 'two' }));
    await waitFor(() => expect(screen.getByRole('button', { name: 'two' })).toHaveAttribute('aria-pressed', 'false'));
  });

  it('unmounts cleanly before ever playing', () => {
    const { unmount } = render(
      <AudioChip src="/x.mp3" label="x">
        x
      </AudioChip>,
    );
    unmount();
    expect(FakeAudio.all).toHaveLength(0);
  });
});

describe('Nav', () => {
  it('links sections, languages and the app', () => {
    render(<Nav t={en} appBase="https://app.test" />);
    // absolute, so the bar also works on the legal pages
    expect(screen.getAllByRole('link', { name: 'Pricing' })[0]).toHaveAttribute('href', '/#pricing');
    expect(screen.getByRole('link', { name: /Open Solo Tube/ })).toHaveAttribute('href', 'https://app.test');
    expect(screen.getByRole('link', { name: 'EN' })).toHaveAttribute('aria-current', 'page');
    expect(screen.getByRole('link', { name: 'VI' })).toHaveAttribute('href', '/vi');
    expect(screen.getByRole('link', { name: en.nav.skip })).toHaveAttribute('href', '#main');
  });

  it('opens and closes the phone menu every way', async () => {
    const user = userEvent.setup();
    render(<Nav t={viCopy} appBase="https://app.test" />);
    const menu = document.querySelector<HTMLButtonElement>('button[aria-controls="landing-menu"]')!;
    expect(menu).toHaveAttribute('aria-label', viCopy.nav.menu);
    expect(menu).toHaveAttribute('aria-expanded', 'false');

    await user.click(menu);
    const dialog = screen.getByRole('dialog', { name: viCopy.nav.menu });
    expect(document.body.style.overflow).toBe('hidden');
    expect(screen.getByRole('button', { name: viCopy.nav.closeMenu })).toHaveFocus();
    await user.keyboard('{Escape}');
    expect(dialog).not.toBeInTheDocument();
    expect(document.body.style.overflow).toBe('');
    expect(menu).toHaveFocus();

    await user.keyboard('{a}');
    await user.click(menu);
    await user.keyboard('{Shift}'); // other keys do nothing
    expect(screen.getByRole('dialog')).toBeInTheDocument();
    await user.click(screen.getByRole('button', { name: viCopy.nav.closeMenu }));
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();

    await user.click(menu);
    await user.click(screen.getByRole('dialog').querySelector('.sheetScrim')!);
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();

    // a section link on another page (here: / for the Vietnamese bar) replaces the menu entry
    const replace = vi.spyOn(pageNav, 'replace').mockImplementation(() => {});
    await user.click(menu);
    await user.click(screen.getByRole('dialog').querySelectorAll('a')[0]!);
    expect(replace).toHaveBeenCalledWith('http://localhost:3000/vi#features');
    replace.mockRestore();
  });

  describe('phone menu history and focus', () => {
    const scroll = vi.fn();
    beforeEach(() => {
      Element.prototype.scrollIntoView = scroll;
      window.history.replaceState(null, '', '/');
    });
    afterEach(() => {
      scroll.mockReset();
      window.history.replaceState(null, '', '/');
    });

    const openMenu = async (user: ReturnType<typeof userEvent.setup>) => {
      render(
        <>
          <Nav t={en} appBase="https://app.test" />
          <section id="faq">faq</section>
        </>,
      );
      await user.click(document.querySelector<HTMLButtonElement>('button[aria-controls="landing-menu"]')!);
      return screen.getByRole('dialog');
    };

    it('Back closes the menu instead of leaving the page', async () => {
      const user = userEvent.setup();
      await openMenu(user);
      expect(window.history.state).toEqual({ 'solotube-menu': true });
      act(() => window.dispatchEvent(new PopStateEvent('popstate', { state: null })));
      expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
    });

    it('closing drops the history entry the menu added', async () => {
      const user = userEvent.setup();
      const back = vi.spyOn(window.history, 'back').mockImplementation(() => {});
      await openMenu(user);
      await user.click(screen.getByRole('button', { name: en.nav.closeMenu }));
      expect(back).toHaveBeenCalledTimes(1);
      const menu = document.querySelector<HTMLButtonElement>('button[aria-controls="landing-menu"]')!;
      // the browser going back may move focus; the menu button gets it again
      menu.blur();
      act(() => window.dispatchEvent(new PopStateEvent('popstate')));
      await waitFor(() => expect(menu).toHaveFocus());
      back.mockRestore();
    });

    it('a section link on this page scrolls there and keeps one history entry', async () => {
      const user = userEvent.setup();
      const back = vi.spyOn(window.history, 'back');
      const dialog = await openMenu(user);
      await user.click(within(dialog).getByRole('link', { name: en.nav.links.faq }));
      expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
      expect(window.location.hash).toBe('#faq');
      expect(window.history.state).toBeNull();
      expect(back).not.toHaveBeenCalled();
      await waitFor(() => expect(scroll).toHaveBeenCalled());
      back.mockRestore();
    });

    it('a link to a section that is not on the page only closes the menu', async () => {
      const user = userEvent.setup();
      render(<Nav t={en} appBase="https://app.test" />);
      await user.click(document.querySelector<HTMLButtonElement>('button[aria-controls="landing-menu"]')!);
      await user.click(within(screen.getByRole('dialog')).getByRole('link', { name: en.nav.links.how }));
      expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
      await new Promise((r) => requestAnimationFrame(r));
      expect(scroll).not.toHaveBeenCalled();
    });

    it('Tab and Shift+Tab stay inside the open menu', async () => {
      const user = userEvent.setup();
      const dialog = await openMenu(user);
      const close = screen.getByRole('button', { name: en.nav.closeMenu });
      expect(close).toHaveFocus();
      await user.tab({ shift: true });
      // the last stop is "Open Solo Tube", so the app is reachable from the menu on any phone
      const theme = within(dialog).getByRole('link', { name: en.nav.open });
      expect(theme).toHaveAttribute('href', 'https://app.test');
      expect(theme).toHaveFocus();
      await user.tab();
      expect(close).toHaveFocus();
      // focus that escaped the sheet comes back in
      (document.activeElement as HTMLElement).blur();
      await user.tab();
      expect(close).toHaveFocus();
      (document.activeElement as HTMLElement).blur();
      await user.tab({ shift: true });
      expect(theme).toHaveFocus();
      // in between, Tab moves normally
      await user.tab({ shift: true });
      expect(theme).not.toHaveFocus();
    });
  });

  it('the language link in the menu replaces the menu entry too', async () => {
    const user = userEvent.setup();
    const replace = vi.spyOn(pageNav, 'replace').mockImplementation(() => {});
    render(<Nav t={en} appBase="https://app.test" />);
    await user.click(document.querySelector<HTMLButtonElement>('button[aria-controls="landing-menu"]')!);
    await user.click(within(screen.getByRole('dialog')).getByRole('link', { name: 'VI' }));
    expect(replace).toHaveBeenCalledWith('http://localhost:3000/vi');
    replace.mockRestore();
  });

  it('pageNav.replace navigates without a new history entry', () => {
    const before = window.history.length;
    pageNav.replace(`${window.location.pathname}#top`);
    expect(window.location.hash).toBe('#top');
    expect(window.history.length).toBe(before);
  });

  it('trapTab ignores other keys, a missing sheet and an empty one', () => {
    const tab = () => new KeyboardEvent('keydown', { key: 'Tab', cancelable: true });
    const other = new KeyboardEvent('keydown', { key: 'a', cancelable: true });
    trapTab(other, document.body);
    expect(other.defaultPrevented).toBe(false);
    const e1 = tab();
    trapTab(e1, null);
    expect(e1.defaultPrevented).toBe(false);
    const e2 = tab();
    trapTab(e2, document.createElement('div'));
    expect(e2.defaultPrevented).toBe(false);
  });

  it('LangSwitch takes custom labels and marks Vietnamese current', () => {
    render(<LangSwitch t={viCopy} labels={['English', 'Tiếng Việt']} />);
    expect(screen.getByRole('link', { name: 'Tiếng Việt' })).toHaveAttribute('aria-current', 'page');
    expect(screen.getByRole('link', { name: 'English' })).not.toHaveAttribute('aria-current');
  });
});
