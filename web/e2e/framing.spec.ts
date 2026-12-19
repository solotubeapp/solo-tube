import { mkdirSync, writeFileSync } from 'node:fs';
import { expect, test, type Page, type TestInfo } from '@playwright/test';
import { PNG } from 'pngjs';
import { CARD_HTML, analyzeFrame } from '../../qa/testcard.mjs';
import { knownEntry, loadKnown } from '../../qa/known.mjs';
import { fakeYoutube, press, startPlaying, wake } from './matrix-helpers';

// Framing matrix of the web app (playwright.matrix.config.ts: every screen of
// qa/devices.json, desktop windows in Chrome, Firefox and Safari). The YouTube embed
// shows the test card of qa/testcard.mjs: a 16:9 picture with a coloured stripe on each
// edge. Each screenshot is measured: all four edges whole, 16:9, and no black bands
// around the picture (Quoc, 2026-12-19, after crops and side bars on desktop windows).
//
// Steps: watch (playing, controls idle), fullscreen (the Full screen button: fills one
// axis, centred), rotate (phones and tablets turned while watching).
// Known problems (qa/known-issues.json) are reported but don't fail.

const SHOTS = process.env.E2E_SHOTS_DIR ?? 'e2e-shots';
const MAX_BAND = 4;
const known = loadKnown();

test.beforeEach(async ({ page }) => {
  await fakeYoutube(page, { card: CARD_HTML });
});

type Step = 'watch' | 'fullscreen' | 'rotate';

async function measure(page: Page, info: TestInfo, step: Step, { fullscreen = false } = {}) {
  const device = String(info.project.metadata.device);
  // CSS-pixel screenshots: the measure works in CSS px whatever the device's ratio.
  const png = await page.screenshot({ scale: 'css' });
  mkdirSync(SHOTS, { recursive: true });
  const file = `framing-${info.project.name}-${step}.png`;
  writeFileSync(`${SHOTS}/${file}`, png);
  const vp = page.viewportSize()!;
  const a = analyzeFrame(PNG.sync.read(png), { maxBand: fullscreen ? Infinity : MAX_BAND });
  const problems = [...a.problems];
  if (!a.found) {
    // Say where the player is, so a failure can be read without the screenshot.
    const where = await page.evaluate(() => {
      const f = document.querySelector('iframe[title="YouTube video player"]')?.getBoundingClientRect();
      return { iframe: f ? [f.x, f.y, f.width, f.height].map(Math.round) : null, scrollY: Math.round(scrollY), inner: [innerWidth, innerHeight] };
    });
    problems[problems.length - 1] += ` (${JSON.stringify(where)})`;
    // Artifacts may not be reachable from where the failure is read: the shot goes in the log.
    if (process.env.CI) console.log(`E2E_SHOT ${file} ${png.toString('base64')}`);
  }
  if (a.found && a.rect && fullscreen) {
    const fillsW = a.rect.w >= vp.width - 2;
    const fillsH = a.rect.h >= vp.height - 2;
    if (!fillsW && !fillsH) problems.push(`fullscreen video is ${Math.round(a.rect.w)}x${Math.round(a.rect.h)} in a ${vp.width}x${vp.height} screen (should fill its width or height)`);
    const cx = a.rect.x + a.rect.w / 2 - vp.width / 2;
    const cy = a.rect.y + a.rect.h / 2 - vp.height / 2;
    if (Math.abs(cx) > 2 || Math.abs(cy) > 2) problems.push(`fullscreen video is off centre by ${cx.toFixed(0)},${cy.toFixed(0)} px`);
  }
  const report = { device, engine: info.project.name, viewport: `${vp.width}x${vp.height}`, step, rect: a.rect, bands: a.bands, problems, file };
  info.annotations.push({ type: 'framing', description: JSON.stringify(report) });
  for (const p of problems) {
    const k = knownEntry(known, { app: 'web', device, step, problem: p });
    if (k) info.annotations.push({ type: 'known', description: `${p} (${k.why})` });
    else expect.soft(p, `${info.project.name} ${step} (${file})`).toBe('');
  }
}

/** The player's controls hide a few seconds after the last pointer move. */
async function idle(page: Page) {
  const touch = await page.evaluate(() => matchMedia('(hover: none), (pointer: coarse)').matches);
  if (!touch) await page.mouse.move(1, page.viewportSize()!.height - 1);
  await page.waitForTimeout(4500);
}

test('the video shows whole and 16:9, inline and in fullscreen', async ({ page }, info) => {
  const kind = String(info.project.metadata.kind);
  await startPlaying(page);
  await idle(page);
  await measure(page, info, 'watch');

  const full = page.getByRole('button', { name: 'Full screen (f)' }).first();
  // iPhone Safari has no element fullscreen API, so no button there; everywhere else the
  // button must be there.
  // A browser without the element fullscreen API (iPhone Safari) gets no button; every
  // other browser must have it.
  const api = await page.evaluate(() => !!(document.fullscreenEnabled || (document as unknown as { webkitFullscreenEnabled?: boolean }).webkitFullscreenEnabled));
  await wake(page, full);
  if (api) await expect(full, 'the Full screen button').toBeVisible();
  if (await full.isVisible().catch(() => false)) {
    await press(page, full);
    await page.waitForTimeout(800);
    await idle(page);
    await measure(page, info, 'fullscreen', { fullscreen: true });
    await page.evaluate(() => document.fullscreenElement && document.exitFullscreen());
    await page.waitForTimeout(800);
  } else {
    info.annotations.push({ type: 'framing', description: 'no Full screen button on this screen' });
  }

  if (kind !== 'desktop') {
    const vp = page.viewportSize()!;
    await page.setViewportSize({ width: vp.height, height: vp.width });
    await idle(page);
    // Playwright's WebKit with a phone profile does not lay the page out at the new size
    // after a resize (innerWidth stays off): that is not a turned iPhone, so it is not
    // measured here. Real turning is covered by the iOS Simulator lanes.
    const inner = await page.evaluate(() => [innerWidth, innerHeight]);
    if (inner[0] !== vp.height || inner[1] !== vp.width) info.annotations.push({ type: 'framing', description: `rotate not measured: the browser laid the page out at ${inner.join('x')}, not ${vp.height}x${vp.width}` });
    else await measure(page, info, 'rotate');
  }
});
