import { readFileSync } from 'node:fs';
import { defineConfig, devices, type Project } from '@playwright/test';

/**
 * The screen matrix of the web app: every screen of qa/devices.json runs
 * e2e/framing.spec.ts (video framing), e2e/audit.spec.ts (every page: layout, errors,
 * accessibility, focus, tap targets) and e2e/behaviour.spec.ts (the watch page under
 * resize, rotation, fullscreen, overlays, Back, autoplay). Desktop windows run in Chrome,
 * Firefox and Safari (WebKit); phones and tablets in their own engine (iPhone, iPad:
 * WebKit; Pixel and bare touch sizes: Chrome).
 *
 * E2E_BASE_URL tests a deployed site; without it the static export in out/ is served
 * (`npm run build` first). E2E_PROJECTS=a,b limits the run (names: <device>-<engine>).
 */
type Entry = { name: string; kind: 'phone' | 'tablet' | 'desktop'; profile?: string; width?: number; height?: number };
const MATRIX: Entry[] = JSON.parse(readFileSync(new URL('../qa/devices.json', import.meta.url), 'utf8')).devices;
const PORT = Number(process.env.E2E_PORT ?? 3221);
const BASE = process.env.E2E_BASE_URL ?? `http://localhost:${PORT}`;
const ONLY = process.env.E2E_PROJECTS?.split(',').filter(Boolean);
const chromiumPath = process.env.E2E_CHROMIUM_PATH;
const ENGINES = [
  ['chrome', devices['Desktop Chrome']],
  ['firefox', devices['Desktop Firefox']],
  ['safari', devices['Desktop Safari']],
] as const;

const projects: Project[] = MATRIX.flatMap((d): Project[] => {
  if (d.profile) {
    const p = devices[d.profile];
    if (!p) throw new Error(`unknown Playwright profile ${d.profile}`);
    const engine = p.defaultBrowserType === 'webkit' ? 'safari' : 'chrome';
    return [{ name: `${d.name}-${engine}`, use: { ...p }, metadata: { device: d.name, kind: d.kind } }];
  }
  if (d.kind !== 'desktop') {
    // A touch size no profile has (folded phone, iPad split view).
    return [{ name: `${d.name}-chrome`, use: { ...devices['Pixel 7'], viewport: { width: d.width!, height: d.height! }, deviceScaleFactor: 2 }, metadata: { device: d.name, kind: d.kind } }];
  }
  return ENGINES.map(([engine, p]) => ({
    name: `${d.name}-${engine}`,
    // The screen is the window: fullscreen fills it. Headless Firefox sizes a fullscreen
    // element to its own screen (1366x768 unless MOZ_HEADLESS_WIDTH/HEIGHT say otherwise).
    use: {
      ...p,
      viewport: { width: d.width!, height: d.height! },
      screen: { width: d.width!, height: d.height! },
      deviceScaleFactor: 1,
      ...(engine === 'firefox' ? { launchOptions: { env: { ...process.env, MOZ_HEADLESS_WIDTH: String(d.width), MOZ_HEADLESS_HEIGHT: String(d.height) } } } : {}),
    },
    metadata: { device: d.name, kind: d.kind },
  }));
})
  .filter((p) => !ONLY || ONLY.includes(p.name!))
  .map((p) => (chromiumPath && (p.use as { defaultBrowserType?: string } | undefined)?.defaultBrowserType === 'chromium' ? { ...p, use: { ...p.use, launchOptions: { executablePath: chromiumPath } } } : p));

export default defineConfig({
  testDir: './e2e',
  testMatch: /(framing|audit|behaviour)\.spec\.ts/,
  fullyParallel: true,
  forbidOnly: !!process.env.CI,
  // No retries: the measure is exact, and a crop that shows one time in two is a bug.
  retries: 0,
  timeout: 60_000,
  reporter: process.env.CI ? [['github'], ['list']] : 'list',
  use: { baseURL: BASE, trace: 'retain-on-failure' },
  projects,
  webServer: process.env.E2E_BASE_URL
    ? undefined
    : {
        command: `npx --yes serve@14 out -l ${PORT} --no-clipboard`,
        url: `http://localhost:${PORT}`,
        reuseExistingServer: !process.env.CI,
        timeout: 60_000,
      },
});
