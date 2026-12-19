import { render } from '@testing-library/react';
import { ICON_PATHS } from './icon-paths';
import { Icon, Logo, Wordmark, applyTheme, currentTheme, parseTheme, themeInitScript, THEME_STORAGE_KEY } from './index';

describe('Icon', () => {
  it('renders the design path, hidden from assistive tech', () => {
    const { container } = render(<Icon name="search" />);
    const svg = container.querySelector('svg')!;
    expect(svg).toHaveAttribute('aria-hidden', 'true');
    expect(svg).toHaveAttribute('width', '20');
    expect(svg).toHaveClass('ic');
    expect(svg.innerHTML).toContain('circle');
  });

  it('takes size, stroke, class and style', () => {
    const { container } = render(<Icon name="play" size={32} strokeWidth={1.5} className="big" style={{ color: 'red' }} />);
    const svg = container.querySelector('svg')!;
    expect(svg).toHaveAttribute('width', '32');
    expect(svg).toHaveAttribute('stroke-width', '1.5');
    expect(svg).toHaveClass('ic', 'big');
    expect(svg.style.color).toBe('red');
  });

  it('has every icon the design uses', () => {
    for (const name of ['menu', 'bell', 'flame', 'loop', 'autopause', 'keyboard', 'google', 'apple'] as const) {
      expect(ICON_PATHS[name]).toMatch(/^</);
    }
  });
});

describe('Logo', () => {
  it('is a labelled image by default with unique gradient ids', () => {
    const { container, getAllByRole } = render(
      <>
        <Logo />
        <Logo size={48} />
      </>,
    );
    expect(getAllByRole('img', { name: 'Solo Tube' })).toHaveLength(2);
    const ids = [...container.querySelectorAll('linearGradient')].map((g) => g.id);
    expect(new Set(ids).size).toBe(ids.length);
    expect(container.querySelectorAll('svg')[1]).toHaveAttribute('width', '48');
  });

  it('is decorative when title is null', () => {
    const { container } = render(<Logo title={null} />);
    const svg = container.querySelector('svg')!;
    expect(svg).toHaveAttribute('aria-hidden', 'true');
    expect(svg).not.toHaveAttribute('role');
  });

  it('wordmark shows the name next to a decorative logo', () => {
    const { container, getByText } = render(<Wordmark size={40} fontSize={22} />);
    expect(getByText('Solo Tube')).toHaveStyle({ fontSize: '22px' });
    expect(container.querySelector('.wordmark')).toHaveStyle({ gap: '12px' });
    expect(container.querySelector('svg')).toHaveAttribute('aria-hidden', 'true');
  });

  it('wordmark has defaults', () => {
    const { getByText } = render(<Wordmark />);
    expect(getByText('Solo Tube')).toHaveStyle({ fontSize: '19px' });
  });
});

describe('theme', () => {
  afterEach(() => {
    document.documentElement.className = '';
    localStorage.clear();
  });

  it('parses only light as light', () => {
    expect(parseTheme('light')).toBe('light');
    expect(parseTheme('dark')).toBe('dark');
    expect(parseTheme(null)).toBe('dark');
  });

  it('applies and remembers a theme', () => {
    applyTheme('light');
    expect(document.documentElement).toHaveClass('t-light');
    expect(currentTheme()).toBe('light');
    expect(localStorage.getItem(THEME_STORAGE_KEY)).toBe('light');
    applyTheme('dark');
    expect(document.documentElement).toHaveClass('t-dark');
    expect(document.documentElement).not.toHaveClass('t-light');
    expect(currentTheme()).toBe('dark');
  });

  it('still applies when storage throws or is missing', () => {
    applyTheme('light', document, {
      setItem: () => {
        throw new Error('quota');
      },
    });
    expect(currentTheme()).toBe('light');
    applyTheme('dark', document, null);
    expect(currentTheme()).toBe('dark');
  });

  it('works without window.localStorage', () => {
    const spy = vi.spyOn(window, 'localStorage', 'get').mockImplementation(() => {
      throw new Error('blocked');
    });
    applyTheme('light');
    expect(currentTheme()).toBe('light');
    spy.mockRestore();
  });

  it('init script applies the saved theme before paint', () => {
    localStorage.setItem(THEME_STORAGE_KEY, 'light');
    new Function(themeInitScript)();
    expect(document.documentElement).toHaveClass('t-light');
    localStorage.setItem(THEME_STORAGE_KEY, 'dark');
    new Function(themeInitScript)();
    expect(document.documentElement).toHaveClass('t-dark');
  });
});

describe('useTheme', () => {
  it('follows the class on <html>', async () => {
    const { renderHook, act: hookAct } = await import('@testing-library/react');
    const { useTheme } = await import('./index');
    document.documentElement.className = 't-dark';
    const { result, unmount } = renderHook(() => useTheme());
    expect(result.current).toBe('dark');
    await hookAct(async () => {
      applyTheme('light');
      await Promise.resolve();
    });
    expect(result.current).toBe('light');
    unmount();
  });

  it('is dark on the server', async () => {
    const { renderToString } = await import('react-dom/server');
    const { useTheme } = await import('./index');
    const Show = () => <span>{useTheme()}</span>;
    expect(renderToString(<Show />)).toContain('dark');
  });
});
