import { THEME_COLORS, themeColorScript } from './theme-color';

describe('themeColorScript', () => {
  const run = () => new Function(themeColorScript)();
  afterEach(() => {
    document.head.innerHTML = '';
    document.documentElement.className = '';
    vi.unstubAllGlobals();
  });

  it('follows the page theme, also when it changes', async () => {
    // two tags: React can add a second one while hydrating; both follow the theme
    document.head.innerHTML = '<meta name="theme-color" content="x"><meta name="theme-color" content="#ffffff">';
    const meta = document.querySelector('meta[name="theme-color"]')!;
    const second = document.querySelectorAll('meta[name="theme-color"]')[1]!;
    document.documentElement.className = 't-light';
    run();
    expect(meta.getAttribute('content')).toBe(THEME_COLORS.light);
    document.documentElement.className = 't-dark';
    await new Promise((r) => setTimeout(r, 0)); // MutationObserver callbacks are microtasks
    expect(meta.getAttribute('content')).toBe(THEME_COLORS.dark);
    expect(second.getAttribute('content')).toBe(THEME_COLORS.dark);
    // a tag React adds to <head> later (hydration) is set too
    const late = document.createElement('meta');
    late.name = 'theme-color';
    late.content = THEME_COLORS.light;
    document.head.append(late);
    await new Promise((r) => setTimeout(r, 0));
    expect(late.getAttribute('content')).toBe(THEME_COLORS.dark);
  });

  it('does nothing without the meta tag or MutationObserver', () => {
    vi.stubGlobal('MutationObserver', undefined);
    expect(run).not.toThrow();
  });
});
