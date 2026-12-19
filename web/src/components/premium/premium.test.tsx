import { act, fireEvent, screen, within } from '@testing-library/react';
import { en } from '@/i18n/en';
import { FREE } from '@/lib/store/learner';
import { LIB } from '@/test/fixtures';
import { renderPage } from '@/test/render';
import { PremiumView } from './PremiumView';

// The form is on screen first, then scrolled away: the phone bar shows only then.
let seen: ((e: { isIntersecting: boolean }[]) => void) | null = null;
beforeEach(() => {
  vi.stubGlobal(
    'IntersectionObserver',
    class {
      constructor(private cb: (e: { isIntersecting: boolean }[]) => void) {}
      observe(el: Element) {
        if (el.tagName !== 'FORM') return;
        seen = this.cb;
        this.cb([{ isIntersecting: true }]);
      }
      unobserve() {}
      disconnect() {}
    },
  );
});
afterEach(() => vi.unstubAllGlobals());

const msg = () => document.querySelector('form [role=status]');
const field = () => screen.getByRole('textbox', { name: 'Email address' });
const submit = async () => {
  await act(async () => void fireEvent.click(screen.getAllByRole('button', { name: 'Notify me at launch', hidden: true })[0]!));
};

afterEach(() => {
  vi.unstubAllEnvs();
  vi.resetModules();
});

describe('Premium', () => {
  it('shows what it adds, the plans and Free vs Premium', () => {
    renderPage(<PremiumView library={LIB} />);
    expect(screen.getByRole('heading', { level: 1, name: 'Understand every word you hear' })).toBeInTheDocument();
    expect(screen.getByText('Unlimited word and sentence lookups')).toBeInTheDocument();
    expect(screen.getByText('Unlimited lookups')).toBeInTheDocument(); // phones
    const bar = screen.getAllByRole('button', { name: 'Notify me at launch', hidden: true }).at(-1)!.parentElement!;
    expect(bar).toHaveClass('mBarAway');
    act(() => seen!([{ isIntersecting: false }]));
    expect(bar).not.toHaveClass('mBarAway');
    const plans = screen.getByRole('group', { name: 'Choose a plan' });
    const year = within(plans).getByRole('radio', { name: /12 months/ });
    const half = within(plans).getByRole('radio', { name: /6 months/ });
    expect(year).toBeChecked();
    expect(within(plans).getByText('599.000đ')).toBeInTheDocument();
    expect(within(plans).getByText('Save 25%')).toBeInTheDocument();
    fireEvent.click(half);
    expect(half).toBeChecked();
    expect(half.closest('label')).toHaveClass('sel');
    const table = screen.getByRole('table');
    expect(within(table).getAllByRole('row')).toHaveLength(8);
    expect(within(table).getByRole('rowheader', { name: 'Dictation practice' })).toBeInTheDocument();
    // A focus page: close button on phones, no tab bar.
    expect(document.querySelector('.focus')).not.toBeNull();
  });

  it('the Free column says the same limits the site uses', () => {
    const rows = Object.fromEntries(en.premium.rows.map(([f, free]) => [f, free]));
    expect(rows['Word and sentence lookups']).toBe(`${FREE.lookupsPerDay} a day`);
    expect(rows['AI explain (grammar and meaning)']).toBe(`${FREE.aiExplains} to try`);
    expect(rows['Saved words and clip flashcards']).toBe(`${FREE.savedWords} words`);
    expect(rows['Dictation practice']).toBe(`${FREE.dictationPerDay} a day`);
  });

  it('on the preview site, says the email was not sent', async () => {
    const fetchMock = vi.fn();
    vi.stubGlobal('fetch', fetchMock);
    renderPage(<PremiumView library={LIB} />, { locale: 'vi' });
    expect(screen.getByText('Chỉ một email khi ra mắt. Không gửi gì khác.')).toBeInTheDocument();
    fireEvent.change(screen.getByRole('textbox', { name: 'Địa chỉ email' }), { target: { value: 'a@b.co' } });
    await act(async () => void fireEvent.submit(screen.getByRole('textbox', { name: 'Địa chỉ email' }).closest('form')!));
    expect(msg()).toHaveTextContent('Đây là trang xem trước');
    expect(fetchMock).not.toHaveBeenCalled();
    vi.unstubAllGlobals();
  });

  it('with an API: checks the address, sends it, and shows failures', async () => {
    vi.stubEnv('NEXT_PUBLIC_API_BASE', 'https://api.example');
    vi.resetModules();
    const { PremiumView: View } = await import('./PremiumView');
    const { renderPage: render } = await import('@/test/render');
    let answer: Promise<Response> = Promise.resolve({ ok: false, status: 503 } as Response);
    const fetchMock = vi.fn(() => answer);
    vi.stubGlobal('fetch', fetchMock);
    render(<View library={LIB} />);
    fireEvent.change(field(), { target: { value: 'nope' } });
    await submit();
    expect(msg()).toHaveTextContent('Please enter a valid email address.');
    expect(field()).toHaveAttribute('aria-invalid', 'true');
    expect(field()).toHaveFocus();
    fireEvent.change(field(), { target: { value: 'me@mail.com' } });
    expect(field()).not.toHaveAttribute('aria-invalid');
    await submit();
    expect(msg()).toHaveTextContent('Couldn’t send right now');
    // While sending: one request only.
    let release!: (r: Response) => void;
    answer = new Promise((r) => (release = r));
    const form = field().closest('form')!;
    await act(async () => void fireEvent.submit(form));
    expect(screen.getByRole('button', { name: 'Sending…' })).toBeDisabled();
    await act(async () => void fireEvent.submit(form));
    expect(fetchMock).toHaveBeenCalledTimes(2);
    await act(async () => release({ ok: true, status: 204 } as Response));
    expect(msg()).toHaveTextContent('Thanks! We’ll email you once, on launch day.');
    expect(field()).toHaveValue('');
    // Typing again keeps the thanks.
    fireEvent.change(field(), { target: { value: 'x' } });
    expect(msg()).toHaveTextContent('Thanks!');
    vi.unstubAllGlobals();
  });
});
