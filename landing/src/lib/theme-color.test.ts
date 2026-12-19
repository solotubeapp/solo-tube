import { THEME_COLORS, themeColorScript } from './theme-color';

describe('themeColorScript', () => {
  const run = () => new Function(themeColorScript)();
  afterEach(() => {
    document.head.innerHTML = '';
    document.documentElement.className = '';
    vi.unstubAllGlobals();
  });

  it('follows the page theme, also when it changes', async () => {
    document.head.innerHTML = '<meta name="theme-color" content="x">';
    const meta = document.querySelector('meta[name="theme-color"]')!;
    document.documentElement.className = 't-light';
    run();
    expect(meta.getAttribute('content')).toBe(THEME_COLORS.light);
    document.documentElement.className = 't-dark';
    await new Promise((r) => setTimeout(r, 0)); // MutationObserver callbacks are microtasks
    expect(meta.getAttribute('content')).toBe(THEME_COLORS.dark);
  });

  it('does nothing without the meta tag or MutationObserver', () => {
    vi.stubGlobal('MutationObserver', undefined);
    expect(run).not.toThrow();
  });
});
