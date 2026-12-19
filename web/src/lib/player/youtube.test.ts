import { IFRAME_API, loadYouTubeApi, playerVars, resetYouTubeApiForTests } from './youtube';

afterEach(() => {
  resetYouTubeApiForTests();
  delete window.YT;
  delete window.onYouTubeIframeAPIReady;
  document.head.innerHTML = '';
});

describe('loadYouTubeApi', () => {
  it('returns an already loaded API', async () => {
    const yt = { Player: vi.fn() };
    window.YT = yt as never;
    await expect(loadYouTubeApi()).resolves.toBe(yt);
  });

  it('injects the script once and resolves when YouTube calls back', async () => {
    const earlier = vi.fn();
    window.onYouTubeIframeAPIReady = earlier;
    const a = loadYouTubeApi();
    const b = loadYouTubeApi();
    expect(a).toBe(b);
    const scripts = document.head.querySelectorAll(`script[src="${IFRAME_API}"]`);
    expect(scripts).toHaveLength(1);
    window.YT = { Player: vi.fn() } as never;
    window.onYouTubeIframeAPIReady!();
    await expect(a).resolves.toBe(window.YT);
    expect(earlier).toHaveBeenCalled();
  });

  it('rejects and allows a retry when the script fails', async () => {
    const a = loadYouTubeApi();
    document.head.querySelector('script')!.dispatchEvent(new Event('error'));
    await expect(a).rejects.toThrow('could not load');
    expect(document.head.querySelector('script')).toBeNull();
    const b = loadYouTubeApi();
    expect(b).not.toBe(a);
    window.YT = { Player: vi.fn() } as never;
    window.onYouTubeIframeAPIReady!();
    await expect(b).resolves.toBeDefined();
  });
});

describe('playerVars', () => {
  it('turns YouTube UI off and sets the start', () => {
    expect(playerVars(0, 'https://x')).toMatchObject({ controls: 0, disablekb: 1, cc_load_policy: 0, playsinline: 1, origin: 'https://x' });
    expect(playerVars(0, 'o')).not.toHaveProperty('start');
    expect(playerVars(12, 'o').start).toBe(12);
  });
});
