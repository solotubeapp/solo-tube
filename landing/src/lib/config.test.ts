import { absoluteUrl, config, trimBase } from './config';

describe('config helpers', () => {
  it('normalises base URLs', () => {
    expect(trimBase('https://a.test///')).toBe('https://a.test');
    expect(trimBase('  ', 'https://fallback.test/')).toBe('https://fallback.test');
    expect(trimBase(undefined)).toBe('');
  });

  it('builds absolute URLs', () => {
    expect(absoluteUrl('/privacy', 'https://a.test/')).toBe('https://a.test/privacy');
    expect(absoluteUrl('privacy', 'https://a.test')).toBe('https://a.test/privacy');
    expect(absoluteUrl('https://other.test/x', 'https://a.test')).toBe('https://other.test/x');
    expect(absoluteUrl('/vi')).toBe(`${config.siteBase}/vi`);
  });

  it('has safe defaults', () => {
    expect(config.appBase).toMatch(/^https:\/\//);
    expect(config.supportEmail).toContain('@');
    expect(config.staticDataDir).toMatch(/data$/);
  });
});

describe('config from the environment', () => {
  afterEach(() => {
    vi.unstubAllEnvs();
    vi.resetModules();
  });

  it('reads every setting', async () => {
    vi.stubEnv('SITE_BASE', 'https://site.test/');
    vi.stubEnv('APP_BASE', 'https://app.test');
    vi.stubEnv('API_BASE', 'https://api.test/');
    vi.stubEnv('APP_STORE_URL', ' https://apps.apple.com/x ');
    vi.stubEnv('PLAY_STORE_URL', 'https://play.google.com/x');
    vi.stubEnv('SUPPORT_EMAIL', 'help@site.test');
    vi.stubEnv('STATIC_DATA_DIR', '/tmp/data');
    vi.resetModules();
    const { config: c } = await import('./config');
    expect(c).toMatchObject({
      siteBase: 'https://site.test',
      appBase: 'https://app.test',
      apiBase: 'https://api.test',
      appStoreUrl: 'https://apps.apple.com/x',
      playStoreUrl: 'https://play.google.com/x',
      supportEmail: 'help@site.test',
      staticDataDir: '/tmp/data',
    });
  });

  it('falls back when settings are missing', async () => {
    vi.stubEnv('APP_STORE_URL', undefined as unknown as string);
    vi.stubEnv('PLAY_STORE_URL', undefined as unknown as string);
    vi.stubEnv('SUPPORT_EMAIL', undefined as unknown as string);
    vi.resetModules();
    const { config: c } = await import('./config');
    expect(c.appStoreUrl).toBe('');
    expect(c.playStoreUrl).toBe('');
    expect(c.supportEmail).toBe('support@watchsolotube.com');
  });
});
