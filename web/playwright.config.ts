import { defineConfig, devices } from '@playwright/test';

/**
 * User-level checks of the built web app in every engine and device class Quoc asked
 * for: desktop Chrome, Firefox and Safari (WebKit), iPhone and iPad (WebKit, portrait and
 * landscape) and Android (Chrome on a Pixel 7).
 *
 * E2E_BASE_URL=https://solotube-web.web.app tests the deployed site (CI, after the
 * deploy); without it the static export in out/ is served locally (`npm run build` first).
 * E2E_PROJECTS=desktop-chrome,android limits the run to the engines installed here.
 */
const PORT = Number(process.env.E2E_PORT ?? 3220);
const BASE = process.env.E2E_BASE_URL ?? `http://localhost:${PORT}`;
const ONLY = process.env.E2E_PROJECTS?.split(',').filter(Boolean);
const desktop = { viewport: { width: 1440, height: 900 } };
// A preinstalled Chromium (dev containers) instead of Playwright's own download.
const chromiumPath = process.env.E2E_CHROMIUM_PATH;

const projects = [
  { name: 'desktop-chrome', use: { ...devices['Desktop Chrome'], ...desktop } },
  { name: 'desktop-firefox', use: { ...devices['Desktop Firefox'], ...desktop } },
  { name: 'desktop-safari', use: { ...devices['Desktop Safari'], ...desktop } },
  { name: 'laptop-safari-1280', use: { ...devices['Desktop Safari'], viewport: { width: 1280, height: 800 } } },
  { name: 'iphone', use: { ...devices['iPhone 15'] } },
  { name: 'iphone-se', use: { ...devices['iPhone SE'] } },
  { name: 'ipad-portrait', use: { ...devices['iPad Pro 11'] } },
  { name: 'ipad-landscape', use: { ...devices['iPad Pro 11 landscape'] } },
  { name: 'android', use: { ...devices['Pixel 7'] } },
]
  .filter((p) => !ONLY || ONLY.includes(p.name))
  .map((p) => (chromiumPath && p.use.defaultBrowserType === 'chromium' ? { ...p, use: { ...p.use, launchOptions: { executablePath: chromiumPath } } } : p));

export default defineConfig({
  testDir: './e2e',
  // The screen matrix has its own config (playwright.matrix.config.ts).
  testIgnore: /(framing|audit|behaviour)\.spec\.ts/,
  fullyParallel: true,
  forbidOnly: !!process.env.CI,
  retries: process.env.CI ? 1 : 0,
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
