import { readFileSync } from 'node:fs';
import { expect, type Locator, type Page, type TestInfo } from '@playwright/test';

/** Shared by the screen-matrix specs (framing, audit, behaviour). */

export const FAKE_YT = readFileSync(new URL('./fake-youtube.js', import.meta.url), 'utf8');
export const VIDEO = 'FbSNfj2S6Pw';
export const OTHER_VIDEO = 'cRDgnLa42PQ';
export const CHANNEL = 'UCBJycsmduvYEL83R_U4JriQ';
export const KEY = 'solotube.learner.v1';
export const THEME_KEY = 'solotube.theme';

/** YouTube's IFrame API is the stand-in (e2e/fake-youtube.js); nothing of YouTube's is fetched. */
export async function fakeYoutube(page: Page, opts: { card?: string; autoplayAllowed?: boolean } = {}) {
  await page.addInitScript(
    ({ card, allowed }) => {
      const w = window as unknown as { __ytCard?: string; __ytAutoplayAllowed?: boolean };
      if (card) w.__ytCard = card;
      if (allowed) w.__ytAutoplayAllowed = true;
    },
    { card: opts.card, allowed: !!opts.autoplayAllowed },
  );
  await page.route(/ytimg\.com|ggpht\.com|googlevideo|youtube-nocookie/, (r) => r.abort());
  await page.route(/youtube\.com\/iframe_api/, (r) => r.fulfill({ contentType: 'text/javascript', body: FAKE_YT }));
  await page.route(/youtube\.com\/(?!iframe_api)/, (r) => r.abort());
}

/** A learner who picked a level, saved words (one due now) and watched a video. */
export async function seed(page: Page, settings: Record<string, unknown> = {}) {
  await page.addInitScript(
    ([key, video, other, extra]) => {
      if (sessionStorage.getItem('e2e-seeded')) return;
      sessionStorage.setItem('e2e-seeded', '1');
      const now = Date.now();
      const day = 86_400_000;
      const card = (due: number) => ({ state: 2, step: null, stability: 3, difficulty: 5, due, lastReview: now - 2 * day, reps: 3, lapses: 0 });
      localStorage.setItem(
        key as string,
        JSON.stringify({
          settings: { level: 'B1', levelPicked: true, showEn: true, showVi: true, rate: 1, autoPause: false, followAlong: true, autoplay: false, ...(extra as object) },
          words: [
            { lemma: 'resource', word: 'resources', videoId: other, t: 26, en: 'Singapore has no natural resources', vi: 'Singapore không có tài nguyên', savedAt: now - day },
            { lemma: 'location', word: 'location', videoId: other, t: 33, en: 'It has a great location', vi: 'Nó có vị trí tuyệt vời', savedAt: now - 2 * day, card: card(now - 3600_000) },
          ],
          progress: { [video as string]: { t: 42, d: 600, at: now - 3600_000 } },
          follows: [],
          savedClips: [],
          savedVideos: [video],
          minutes: {},
        }),
      );
    },
    [KEY, VIDEO, OTHER_VIDEO, settings] as const,
  );
}

/** Page errors, unhandled promise rejections and console errors (YouTube/blocked noise aside). */
export function errorsOf(page: Page) {
  const errors: string[] = [];
  void page.addInitScript(() => {
    window.addEventListener('unhandledrejection', (e) => console.error(`unhandled rejection: ${String((e as PromiseRejectionEvent).reason)}`));
  });
  page.on('pageerror', (e) => errors.push(`page error: ${e.message}`));
  // A file of the site's own that fails to load (the console line below says only
  // "Failed to load resource", so it is caught here by its address).
  page.on('response', (r) => {
    const u = new URL(r.url());
    if (r.status() >= 400 && u.origin === new URL(page.url() || r.url()).origin) errors.push(`${r.status()} for ${u.pathname}`);
  });
  page.on('console', (m) => {
    if (m.type() === 'error' && !/ytimg|ggpht|youtube|googlevideo|Failed to load resource/i.test(m.text())) errors.push(m.text());
  });
  return errors;
}

export const isTouch = (page: Page) => page.evaluate(() => matchMedia('(hover: none), (pointer: coarse)').matches);

/**
 * A click or tap where the element is on screen, as a person does. Playwright's own
 * click() first scrolls every scrollable ancestor to the element, the player's clipping
 * box included (overflow: hidden can still be scrolled), which moves things a person
 * could never move.
 */
export async function press(page: Page, el: Locator) {
  let b = await el.boundingBox();
  // Re-rendered just now (React swapped the node): look again before giving up.
  for (let i = 0; !b && i < 5; i++) {
    await page.waitForTimeout(200);
    b = await el.boundingBox();
  }
  if (!b) throw new Error('element not on screen');
  const x = b.x + b.width / 2;
  const y = b.y + b.height / 2;
  if (await isTouch(page)) await page.touchscreen.tap(x, y);
  else await page.mouse.click(x, y);
}

/** Opens the watch page and starts the video with the big Play button; waits for captions. */
export async function startPlaying(page: Page, video = VIDEO) {
  await page.goto(`/watch/${video}`);
  const big = page.getByRole('button', { name: 'Play (k)' }).first();
  await expect(big).toBeVisible({ timeout: 15_000 });
  // The page may still be settling (thumbnails, Up next) when the button first shows: a
  // press that lands while it moves is pressed again, as a person would.
  const word = page.locator('[data-word]').filter({ visible: true }).first();
  for (let i = 0; i < 3; i++) {
    if (await big.isVisible()) await press(page, big);
    await word.waitFor({ state: 'visible', timeout: 4_000 }).catch(() => {});
    if (await word.isVisible()) break;
  }
  await expect(word).toBeVisible({ timeout: 4_000 });
}

/** The live (not destroyed) stand-in players: state 1 = playing. */
export const players = (page: Page) =>
  page.evaluate(() =>
    (
      (window as unknown as { __ytPlayers?: { state: number; id: string; destroyed?: boolean; f: HTMLIFrameElement; getCurrentTime(): number }[] }).__ytPlayers ?? []
    )
      .filter((p) => !p.destroyed && p.f.isConnected)
      .map((p) => ({ state: p.state, id: p.id, t: Math.round(p.getCurrentTime() * 10) / 10 })),
  );

export const metaOf = (info: TestInfo) => ({ device: String(info.project.metadata.device), kind: String(info.project.metadata.kind) });

/**
 * Shows the player's controls: the pointer over the video, or a tap on it (a second tap
 * when the first one hid controls that were already up).
 */
export async function wake(page: Page, control: Locator) {
  for (let i = 0; i < 2; i++) {
    const b = await page.locator('iframe[title="YouTube video player"]').first().boundingBox();
    if (!b) return;
    const x = b.x + b.width / 2;
    const y = Math.max(b.y, 0) + Math.min(b.height, page.viewportSize()!.height) / 3;
    if (await isTouch(page)) await page.touchscreen.tap(x, y);
    else await page.mouse.move(x, y, { steps: 3 });
    await page.waitForTimeout(300);
    if (await control.isVisible()) return;
  }
}

/**
 * Taps the first word of the captions and returns the word card and where the word was.
 * The captions move on every second or two: a tap that landed as the line changed missed
 * its word, so the word now there is tapped once more (a person would too).
 */
export async function openWordCard(page: Page) {
  const card = page.getByRole('dialog', { name: /^Word: / });
  const word = page.locator('[data-word]').filter({ visible: true }).first();
  let at = await word.boundingBox();
  await press(page, word);
  if (!(await card.waitFor({ timeout: 2_000 }).then(() => true, () => false))) {
    at = await word.boundingBox();
    await press(page, word);
  }
  await expect(card).toBeVisible();
  return { card, at };
}
