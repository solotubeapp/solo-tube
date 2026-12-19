import { mkdirSync, writeFileSync } from 'node:fs';
import { expect, test, type Locator, type Page, type TestInfo } from '@playwright/test';
import { PNG } from 'pngjs';
import { CARD_HTML, analyzeFrame } from '../../qa/testcard.mjs';
import { knownEntry, loadKnown } from '../../qa/known.mjs';

// Framing matrix of the web app (playwright.framing.config.ts: every screen of
// qa/devices.json, desktop windows in Chrome, Firefox and Safari). The YouTube embed
// shows the test card of qa/testcard.mjs: a 16:9 picture with a coloured stripe on each
// edge. Each screenshot is measured: all four edges whole, 16:9, and no black bands
// around the picture (Quoc, 2026-12-19, after crops and side bars on desktop windows).
//
// Steps: watch (playing, controls idle), fullscreen (the Full screen button: fills one
// axis, centred), rotate (phones and tablets turned while watching).
// Known problems (qa/known-issues.json) are reported but don't fail.

const SHOTS = process.env.E2E_SHOTS_DIR ?? 'e2e-shots';
const FAKE_YT = (await import('node:fs')).readFileSync(new URL('./fake-youtube.js', import.meta.url), 'utf8');
const VIDEO = 'FbSNfj2S6Pw';
const MAX_BAND = 4;
const known = loadKnown();

test.beforeEach(async ({ page }) => {
  await page.addInitScript((card) => ((window as unknown as { __ytCard: string }).__ytCard = card), CARD_HTML);
  await page.route(/ytimg\.com|ggpht\.com|googlevideo|youtube-nocookie/, (r) => r.abort());
  await page.route(/youtube\.com\/iframe_api/, (r) => r.fulfill({ contentType: 'text/javascript', body: FAKE_YT }));
  await page.route(/youtube\.com\/(?!iframe_api)/, (r) => r.abort());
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

async function startPlaying(page: Page) {
  await page.goto(`/watch/${VIDEO}`);
  const big = page.getByRole('button', { name: 'Play (k)' }).first();
  await expect(big).toBeVisible({ timeout: 15_000 });
  await press(page, big);
  await expect(page.locator('[data-word]').filter({ visible: true }).first()).toBeVisible({ timeout: 10_000 });
}

/** The player's controls hide a few seconds after the last pointer move. */
async function idle(page: Page) {
  const touch = await page.evaluate(() => matchMedia('(hover: none), (pointer: coarse)').matches);
  if (!touch) await page.mouse.move(1, page.viewportSize()!.height - 1);
  await page.waitForTimeout(4500);
}

/**
 * A click or tap where the button is on screen, as a person does. Playwright's own
 * click() first scrolls every scrollable ancestor to the element, the player's clipping
 * box included (overflow: hidden can still be scrolled), which shifts the video in its
 * crop: that is the test moving the picture, not the app.
 */
async function press(page: Page, el: Locator) {
  const b = await el.boundingBox();
  if (!b) throw new Error('button not on screen');
  const x = b.x + b.width / 2;
  const y = b.y + b.height / 2;
  const touch = await page.evaluate(() => matchMedia('(hover: none), (pointer: coarse)').matches);
  if (touch) await page.touchscreen.tap(x, y);
  else await page.mouse.click(x, y);
}

/** Shows the player's controls again: the pointer over the video, or a tap on it. */
async function wake(page: Page) {
  const b = await page.locator('iframe[title="YouTube video player"]').first().boundingBox();
  if (!b) return;
  const x = b.x + b.width / 2;
  const y = Math.max(b.y, 0) + Math.min(b.height, page.viewportSize()!.height) / 3;
  const touch = await page.evaluate(() => matchMedia('(hover: none), (pointer: coarse)').matches);
  if (touch) await page.touchscreen.tap(x, y);
  else await page.mouse.move(x, y, { steps: 3 });
  await page.waitForTimeout(300);
}

test('the video shows whole and 16:9, inline and in fullscreen', async ({ page }, info) => {
  const kind = String(info.project.metadata.kind);
  await startPlaying(page);
  await idle(page);
  await measure(page, info, 'watch');

  const full = page.getByRole('button', { name: 'Full screen (f)' }).first();
  // iPhone Safari has no element fullscreen API, so no button there; everywhere else the
  // button must be there.
  const iphone = /^iphone/.test(String(info.project.metadata.device));
  await wake(page);
  if (!iphone) await expect(full, 'the Full screen button').toBeVisible();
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
    await measure(page, info, 'rotate');
  }
});
