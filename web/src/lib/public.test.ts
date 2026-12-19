describe('public settings', () => {
  afterEach(() => {
    vi.unstubAllEnvs();
    vi.resetModules();
  });

  it('defaults to the preview sites', async () => {
    const { PUBLIC, landingPage } = await import('./public');
    expect(PUBLIC).toEqual({ landingBase: 'https://solotube-landing.web.app', siteBase: 'https://solotube-web.web.app', apiBase: '' });
    expect(landingPage('/terms')).toBe('https://solotube-landing.web.app/terms');
    expect(landingPage('vi#pricing')).toBe('https://solotube-landing.web.app/vi#pricing');
  });

  it('reads NEXT_PUBLIC_* and trims slashes', async () => {
    vi.stubEnv('NEXT_PUBLIC_LANDING_BASE', ' https://solotube.app/ ');
    vi.stubEnv('NEXT_PUBLIC_API_BASE', 'https://api.solotube.app//');
    const { PUBLIC } = await import('./public');
    expect(PUBLIC.landingBase).toBe('https://solotube.app');
    expect(PUBLIC.apiBase).toBe('https://api.solotube.app');
  });
});
