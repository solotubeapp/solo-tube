import { act, fireEvent, render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { en, vi as viCopy } from '@/content/landing';
import { AudioChip } from './AudioChip';
import { LangSwitch, Nav } from './Nav';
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
    expect(await screen.findByText(en.notify.preview)).toHaveClass('notifyErr');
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
    expect(screen.getAllByRole('link', { name: 'Pricing' })[0]).toHaveAttribute('href', '#pricing');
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

    await user.click(menu);
    const sheetLinks = screen.getByRole('dialog').querySelectorAll('a');
    await user.click(sheetLinks[0]!);
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
  });

  it('LangSwitch takes custom labels and marks Vietnamese current', () => {
    render(<LangSwitch t={viCopy} labels={['English', 'Tiếng Việt']} />);
    expect(screen.getByRole('link', { name: 'Tiếng Việt' })).toHaveAttribute('aria-current', 'page');
    expect(screen.getByRole('link', { name: 'English' })).not.toHaveAttribute('aria-current');
  });
});
