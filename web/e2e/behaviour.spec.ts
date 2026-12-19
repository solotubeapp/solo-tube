import { expect, test, type Page } from '@playwright/test';
import { knownEntry, loadKnown } from '../../qa/known.mjs';
import { VIDEO, errorsOf, fakeYoutube, metaOf, players, press, seed, startPlaying, wake } from './matrix-helpers';

// The watch page under what people do while a video plays, on every screen of
// qa/devices.json (playwright.matrix.config.ts). Each test stands for bugs past QA rounds
// found by hand (/mnt/project-files/ci/bug-catalog.md):
//   C1  resizing the window across breakpoints / turning the device keeps the same video
//       playing from where it was (it used to stop, or start over);
//   C4  the word card stays on screen, off the tapped word, and inside the fullscreen
//       player in fullscreen (it used to render outside it: invisible);
//   C9  on phones (word card = bottom sheet) Back closes it before it leaves the page;
//       a wrong id shows "not found";
//   C2  autoplay: at the end the next video starts playing by itself (the stand-in player
//       refuses to play without a user gesture, like Chrome and Safari).

const KNOWN = loadKnown();
function check(found: string[], device: string, info: { annotations: { type: string; description?: string }[] }) {
  const fresh = found.filter((p) => {
    const k = knownEntry(KNOWN, { app: 'web', device, step: 'behaviour', problem: p });
    if (k) info.annotations.push({ type: 'known', description: `${p} (${k.why})` });
    return !k;
  });
  expect.soft(fresh).toEqual([]);
}

async function playing(page: Page) {
  const live = await players(page);
  return live.length === 1 && live[0]!.state === 1 ? live[0]! : null;
}

test.beforeEach(async ({ page }) => {
  await fakeYoutube(page);
});

test('resizing or turning the device keeps the same video playing from where it was', async ({ page }, info) => {
  const { device, kind } = metaOf(info);
  const errors = errorsOf(page);
  await seed(page);
  await startPlaying(page);
  await expect.poll(async () => (await playing(page))?.id).toBe(VIDEO);
  const vp = page.viewportSize()!;
  // Every layout breakpoint of the web app's CSS, both ways; a touch device turns.
  const sizes =
    kind === 'desktop'
      ? [1280, 1024, 1023, 900, 768, 767, 600, 480, 1440, vp.width].map((w) => ({ width: w, height: vp.height }))
      : [{ width: vp.height, height: vp.width }, vp];
  const problems: string[] = [];
  let before = (await playing(page))!.t;
  let rebuilt = 0;
  for (const s of sizes) {
    const count = await page.evaluate(() => (window as unknown as { __ytPlayers: unknown[] }).__ytPlayers.length);
    await page.setViewportSize(s);
    // A layout change may move the player to a new element; it must go on from the same
    // moment. Let the layout settle first (the old player can still be playing for a frame
    // or two before it is swapped out).
    await page.waitForTimeout(700);
    await expect.poll(async () => (await playing(page))?.id, { timeout: 5_000 }).toBe(VIDEO).catch(() => {});
    const now = await playing(page);
    if (now?.id !== VIDEO) {
      const calls = await page.evaluate(() => (window as unknown as { __ytCalls: string[] }).__ytCalls.slice(-10).join(', '));
      problems.push(`at ${s.width}x${s.height} the video is not playing any more (players: ${JSON.stringify(await players(page))}; last calls: ${calls})`);
    }
    else if (now.t < before - 1) problems.push(`at ${s.width}x${s.height} the video went back from ${before}s to ${now.t}s (it lost its place)`);
    if (problems.length) break;
    if ((await page.evaluate(() => (window as unknown as { __ytPlayers: unknown[] }).__ytPlayers.length)) > count) rebuilt++;
    before = now!.t;
  }
  if (rebuilt) info.annotations.push({ type: 'note', description: `the player was rebuilt ${rebuilt} time(s) while resizing (it went on from the same moment)` });
  check(problems, device, info);
  expect(errors).toEqual([]);
});

test('the word card stays on screen and off the tapped word; inside the player in fullscreen', async ({ page }, info) => {
  const { device } = metaOf(info);
  await seed(page);
  await startPlaying(page);
  const problems: string[] = [];
  const openCard = async (where: string) => {
    const card = page.getByRole('dialog', { name: /^Word: / });
    const word = page.locator('[data-word]').filter({ visible: true }).first();
    let wb = await word.boundingBox();
    await press(page, word);
    // The captions move on every second or two: a tap that landed as the line changed
    // missed its word, so tap the word now there (a person would too).
    if (!(await card.waitFor({ timeout: 2_000 }).then(() => true, () => false))) {
      wb = await word.boundingBox();
      await press(page, word);
    }
    await expect(card).toBeVisible();
    await page.waitForTimeout(400);
    const r = await card.evaluate((el) => {
      const b = el.getBoundingClientRect();
      const fs = document.fullscreenElement;
      const cx = b.x + b.width / 2;
      const cy = b.y + Math.min(b.height / 2, 20);
      const hit = document.elementFromPoint(Math.max(0, Math.min(innerWidth - 1, cx)), Math.max(0, Math.min(innerHeight - 1, cy)));
      return { x: b.x, y: b.y, w: b.width, h: b.height, vw: innerWidth, vh: innerHeight, inFs: fs ? fs.contains(el) : null, onTop: !!hit && el.contains(hit) };
    });
    if (r.x < -1 || r.y < -1 || r.x + r.w > r.vw + 1 || r.y + r.h > r.vh + 1) problems.push(`${where}: the word card (${Math.round(r.x)},${Math.round(r.y)} ${Math.round(r.w)}x${Math.round(r.h)}) is not inside the ${r.vw}x${r.vh} screen`);
    if (wb && !(r.x >= wb.x + wb.width || r.x + r.w <= wb.x || r.y >= wb.y + wb.height || r.y + r.h <= wb.y)) problems.push(`${where}: the word card covers the word that was tapped`);
    if (r.inFs === false) problems.push(`${where}: the word card is outside the fullscreen player (invisible in fullscreen)`);
    if (!r.onTop) problems.push(`${where}: something covers the word card`);
    // Its close button (Escape in fullscreen belongs to the browser: it leaves fullscreen).
    await press(page, card.getByRole('button', { name: /^Close/ }).first());
    await expect(card).toBeHidden();
  };
  await openCard('inline');
  const full = page.getByRole('button', { name: 'Full screen (f)' }).first();
  if (await full.count()) {
    await wake(page, full);
    await press(page, full);
    await page.waitForTimeout(800);
    if (await page.evaluate(() => !!document.fullscreenElement)) await openCard('fullscreen');
  }
  check(problems, device, info);
});

test('Back closes the word sheet before it leaves the page', async ({ page }, info) => {
  const { device } = metaOf(info);
  await seed(page);
  await page.goto('/');
  await startPlaying(page);
  const url = page.url();
  const word = page.locator('[data-word]').filter({ visible: true }).first();
  await press(page, word);
  const card = page.getByRole('dialog', { name: /^Word: / });
  await expect(card).toBeVisible();
  // Desktop and tablet show a small card by the word (like a popover): Back is the page's.
  const sheet = await card.evaluate((el) => el.getBoundingClientRect().width >= innerWidth - 2);
  test.skip(!sheet, 'the word card is a bottom sheet on phones only');
  await page.goBack();
  await page.waitForTimeout(600);
  const problems: string[] = [];
  if (page.url() !== url) problems.push(`Back left the watch page (now ${new URL(page.url()).pathname}) instead of closing the word card`);
  else if (await card.isVisible()) problems.push('Back did nothing: the word card is still open');
  check(problems, device, info);
});

for (const path of ['/watch/zzzzzzzzzzz', '/channel/UCzzzzzzzzzzzzzzzzzzzzzz', '/clips/zzzzzzzzzzz', '/vi/watch/zzzzzzzzzzz']) {
  test(`a wrong id shows "not found": ${path}`, async ({ page }, info) => {
    test.skip(!['desktop-1440x900', 'pixel-7'].includes(metaOf(info).device), 'one desktop and one phone');
    await page.goto(path);
    await expect(page.getByText(/not found|could not find|can.t find|doesn.t exist|404|không tìm thấy|không có/i).first()).toBeVisible({ timeout: 5_000 });
  });
}

test('autoplay: at the end the next video starts by itself', async ({ page }, info) => {
  const { device } = metaOf(info);
  const errors = errorsOf(page);
  await seed(page, { autoplay: true });
  await page.addInitScript(() => ((window as unknown as { __ytEndAt: number }).__ytEndAt = 46));
  await startPlaying(page);
  const problems: string[] = [];
  // The seeded learner left this video at 0:42: 4 s more, then the 5 s countdown, then the
  // next video must play.
  try {
    await expect.poll(async () => new URL(page.url()).pathname, { timeout: 20_000 }).not.toBe(`/watch/${VIDEO}`);
    await expect.poll(() => playing(page), { timeout: 10_000, message: 'the next video plays' }).not.toBeNull();
  } catch {
    const calls = await page.evaluate(() => (window as unknown as { __ytCalls: string[] }).__ytCalls.slice(-8).join(', '));
    problems.push(`autoplay did not play the next video (url ${new URL(page.url()).pathname}, players ${JSON.stringify(await players(page))}, last calls: ${calls})`);
  }
  check(problems, device, info);
  expect(errors).toEqual([]);
});
