import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { expect, test, type Page, type TestInfo } from '@playwright/test';

// User-level checks of the web app as a learner uses it, in every engine and device of
// playwright.config.ts. YouTube can't play on CI (bot check) or in the dev container, so
// its IFrame API is swapped for e2e/fake-youtube.js, which plays on a wall clock and
// fires the same events: the page's own player layer, captions, word card, learning
// controls and dictation are what is tested. Thumbnails (YouTube's image CDN) are blocked
// so the fallbacks are checked too. Screenshots go to E2E_SHOTS_DIR for the review.

const SHOTS = process.env.E2E_SHOTS_DIR ?? 'e2e-shots';
const FAKE_YT = readFileSync(new URL('./fake-youtube.js', import.meta.url), 'utf8');
const VIDEO = 'FbSNfj2S6Pw';
const CHANNEL = 'UCBJycsmduvYEL83R_U4JriQ';
const KEY = 'solotube.learner.v1';

test.beforeEach(async ({ page }) => {
  await page.route(/ytimg\.com|ggpht\.com|googlevideo|youtube-nocookie/, (r) => r.abort());
  await page.route(/youtube\.com\/iframe_api/, (r) => r.fulfill({ contentType: 'text/javascript', body: FAKE_YT }));
  await page.route(/youtube\.com\/(?!iframe_api)/, (r) => r.abort());
});

const errorsOf = (page: Page) => {
  const errors: string[] = [];
  page.on('pageerror', (e) => errors.push(e.message));
  page.on('console', (m) => {
    if (m.type() === 'error' && !/ytimg|ggpht|youtube|ERR_FAILED|ERR_ABORTED|blocked|Failed to load resource/i.test(m.text())) errors.push(m.text());
  });
  return errors;
};

async function noHorizontalScroll(page: Page) {
  const { sw, vw } = await page.evaluate(() => ({ sw: document.documentElement.scrollWidth, vw: document.documentElement.clientWidth }));
  expect(sw, 'page is wider than the screen').toBeLessThanOrEqual(vw);
}

/** Elements that stick out past the right or left edge (a cut-off button, a wide table…). */
async function offscreen(page: Page) {
  return page.evaluate(() => {
    const vw = document.documentElement.clientWidth;
    const out: string[] = [];
    for (const el of Array.from(document.querySelectorAll<HTMLElement>('main *, header *, nav *'))) {
      const r = el.getBoundingClientRect();
      if (!r.width || !r.height) continue;
      const cs = getComputedStyle(el);
      if (cs.visibility === 'hidden' || cs.position === 'fixed') continue;
      // Rows that scroll sideways on purpose (chips, shelves) clip their children.
      let clipped = false;
      for (let p = el.parentElement; p && p !== document.body; p = p.parentElement) {
        const ox = getComputedStyle(p).overflowX;
        if (ox === 'auto' || ox === 'scroll' || ox === 'hidden' || ox === 'clip') {
          clipped = true;
          break;
        }
      }
      if (clipped || el.closest('[aria-hidden="true"]')) continue;
      if (r.right > vw + 1 || r.left < -1) out.push(`${el.tagName.toLowerCase()}.${String(el.className)}`.slice(0, 90));
    }
    return out.slice(0, 10);
  });
}

async function shot(page: Page, info: TestInfo, name: string, fullPage = true) {
  await page.evaluate(() => document.fonts.ready);
  const body = await page.screenshot({ fullPage, scale: 'css' });
  await info.attach(name, { body, contentType: 'image/png' });
  mkdirSync(SHOTS, { recursive: true });
  writeFileSync(`${SHOTS}/${info.project.name}--${name}.png`, body);
}

const isTouch = (page: Page) => page.evaluate(() => matchMedia('(hover: none), (pointer: coarse)').matches);

/** A learner who picked a level, saved words (one due now) and watched a video. */
async function seed(page: Page) {
  await page.addInitScript(
    ([key, video]) => {
      if (sessionStorage.getItem('e2e-seeded')) return;
      sessionStorage.setItem('e2e-seeded', '1');
      const now = Date.now();
      const day = 86_400_000;
      const card = (due: number) => ({ state: 2, step: null, stability: 3, difficulty: 5, due, lastReview: now - 2 * day, reps: 3, lapses: 0 });
      localStorage.setItem(
        key,
        JSON.stringify({
          settings: { level: 'B1', levelPicked: true, showEn: true, showVi: true, rate: 1, autoPause: false, followAlong: true, autoplay: false },
          words: [
            {
              lemma: 'resource',
              word: 'resources',
              videoId: 'cRDgnLa42PQ',
              t: 26,
              en: 'Singapore has no natural resources',
              vi: 'Singapore không có tài nguyên',
              savedAt: now - day,
            },
            {
              lemma: 'location',
              word: 'location',
              videoId: 'cRDgnLa42PQ',
              t: 33,
              en: 'It has a great location',
              vi: 'Nó có vị trí tuyệt vời',
              savedAt: now - 2 * day,
              card: card(now - 3600_000),
            },
            {
              lemma: 'probability',
              word: 'probability',
              videoId: 'R13BD8qKeTg',
              t: 72,
              en: 'The probability is low',
              vi: 'Xác suất thấp',
              savedAt: now - 3 * day,
              card: card(now + 5 * day),
            },
          ],
          progress: { [video]: { t: 42, d: 600, at: now - 3600_000 } },
          follows: [],
          savedClips: [],
          savedVideos: [video],
          minutes: {},
        }),
      );
    },
    [KEY, VIDEO] as const,
  );
}

// Every page a learner can open: it renders, has its heading, no errors, no sideways scroll.
const PAGES: [path: string, name: string, heading: RegExp | null][] = [
  ['/', 'home', null],
  ['/vi', 'home-vi', null],
  [`/watch/${VIDEO}`, 'watch', /./],
  ['/search?q=productivity', 'search', null],
  [`/channel/${CHANNEL}`, 'channel', /./],
  ['/clips', 'clips', null],
  ['/words', 'words', /Words/],
  ['/words/review', 'review', null],
  ['/words/dictation', 'dictation', null],
  ['/premium', 'premium', /Understand every word/],
  ['/vi/premium', 'premium-vi', /Hiểu từng từ/],
  ['/library', 'library', /Library/],
  ['/history', 'history', /History/],
  ['/saved', 'saved', /Saved/],
  ['/following', 'following', /Following/],
  ['/settings', 'settings', /Settings/],
  ['/vi/settings', 'settings-vi', /Cài đặt/],
];

for (const [path, name, heading] of PAGES) {
  test(`page ${path}`, async ({ page }, info) => {
    const errors = errorsOf(page);
    await seed(page);
    const res = await page.goto(path);
    expect(res?.status(), 'HTTP status').toBeLessThan(400);
    await expect(page.locator('html')).toHaveAttribute('lang', path.startsWith('/vi') ? 'vi' : 'en');
    await expect(page).toHaveTitle(/Solo Tube/);
    await expect(page.locator('main')).toBeVisible();
    if (heading) await expect(page.locator('h1').first()).toHaveText(heading);
    // Wait for client-only parts (skeletons) to settle.
    await page.waitForLoadState('networkidle');
    await page.waitForTimeout(400);
    expect(await offscreen(page)).toEqual([]);
    await noHorizontalScroll(page);
    await shot(page, info, name);
    expect(errors).toEqual([]);
  });
}

test('unknown pages get the 404 page', async ({ page }, info) => {
  const res = await page.goto('/no-such-page');
  expect(res?.status()).toBe(404);
  await expect(page.getByRole('link', { name: /home/i }).first()).toBeVisible();
  await noHorizontalScroll(page);
  await shot(page, info, '404', false);
});

test('watch: play, captions over the video, look up a word and save it', async ({ page }, info) => {
  const errors = errorsOf(page);
  await page.goto(`/watch/${VIDEO}`);
  const big = page.getByRole('button', { name: 'Play (k)' }).first();
  await expect(big).toBeVisible({ timeout: 15_000 });
  await big.click();
  // English + Vietnamese captions are drawn over the video by the page itself.
  const word = page.locator('[data-word]').filter({ visible: true }).first();
  await expect(word).toBeVisible({ timeout: 10_000 });
  await expect(page.locator('[lang="vi"]').filter({ hasText: /\S/ }).first()).toBeVisible();
  await shot(page, info, 'watch-playing', false);

  // Pick a word the dictionary knows (truth, productivity…), click/tap it.
  const known = page.locator('[data-word="productivity"], [data-word="truth"], [data-word="apps"], [data-word="system"]').filter({ visible: true });
  await expect(known.first()).toBeVisible({ timeout: 15_000 });
  const picked = (await known.first().getAttribute('data-word'))!;
  if (await isTouch(page)) await known.first().tap();
  else await known.first().click();
  const card = page.getByRole('dialog', { name: /^Word: / });
  await expect(card).toBeVisible();
  await shot(page, info, 'watch-word-card', false);
  await card.getByRole('button', { name: 'Save word' }).click();
  await expect(page.getByText(/saved to Words/).first()).toBeVisible();
  await card.getByRole('button', { name: /^Close/ }).click();
  await expect(card).toBeHidden();

  // Watched past 3 s, then leave: the word is in Words, the video in History.
  await page.waitForTimeout(3500);
  // Diagnostics in the CI log (how many players were made, what was called, where it is).
  const diag = await page.evaluate(() => ({
    made: (window as unknown as { __ytMade?: number }).__ytMade,
    calls: (window as unknown as { __ytCalls?: string[] }).__ytCalls?.slice(-20),
    state: document.querySelector<HTMLElement>('[data-state]')?.dataset.state,
    time: document.querySelector('[role=slider]')?.getAttribute('aria-valuetext'),
  }));
  console.log(`E2E_DIAG ${info.project.name} ${JSON.stringify(diag)}`);
  await page.goto('/words');
  await expect(page.locator('main')).toContainText(new RegExp(picked.replace(/s$/, ''), 'i'));
  await page.goto('/history');
  await expect(page.locator('main')).toContainText(/productiv/i);
  expect(errors).toEqual([]);
});

test('watch: learning controls (next sentence, loop, speed) drive the player', async ({ page }) => {
  await page.goto(`/watch/${VIDEO}`);
  await page.getByRole('button', { name: 'Play (k)' }).first().click();
  await expect(page.locator('[data-word]').first()).toBeVisible({ timeout: 10_000 });
  const controls = page
    .getByRole('group', { name: 'Learning controls' })
    .or(page.getByRole('toolbar', { name: 'Learning controls' }))
    .first();
  await controls.scrollIntoViewIfNeeded();
  await controls.getByRole('button', { name: /^Next/ }).first().click();
  await expect.poll(() => page.evaluate(() => (window as unknown as { __ytCalls: string[] }).__ytCalls.some((c) => c.startsWith('seek:')))).toBe(true);
  const speed = controls.getByRole('button', { name: /speed|1×|1x/i }).first();
  if (await speed.count()) {
    await speed.click();
    await expect.poll(() => page.evaluate(() => (window as unknown as { __ytCalls: string[] }).__ytCalls.some((c) => c.startsWith('rate:')))).toBe(true);
  }
});

test('search finds videos and subtitle lines', async ({ page }, info) => {
  await page.goto('/');
  const box = page.getByRole('searchbox').filter({ visible: true }).first();
  if (!(await box.count())) await page.getByRole('button', { name: 'Search' }).filter({ visible: true }).first().click();
  const input = page.getByRole('searchbox').filter({ visible: true }).first();
  await input.fill('productivity');
  await input.press('Enter');
  await expect(page).toHaveURL(/\/search\?q=productivity/);
  await expect(page.locator('main')).toContainText(/productivity/i);
  await shot(page, info, 'search-results');
});

test('flashcards: the due word can be reviewed', async ({ page }, info) => {
  await seed(page);
  await page.goto('/words/review');
  await expect(page.getByText(/location/i).first()).toBeVisible();
  await page.getByRole('button', { name: 'Show meaning' }).click();
  await shot(page, info, 'review-back', false);
  await page.getByRole('button', { name: 'Got it' }).click();
  // The other saved word without a card yet is new, so it comes up too.
  for (let i = 0; i < 3 && !(await page.getByText('Done for now').isVisible()); i++) {
    await page.getByRole('button', { name: 'Show meaning' }).click();
    await page.getByRole('button', { name: 'Got it' }).click();
  }
  await expect(page.getByText('Done for now')).toBeVisible();
});

test('dictation: hear a sentence, type it, check it', async ({ page }, info) => {
  const errors = errorsOf(page);
  await seed(page);
  await page.goto('/words/dictation');
  const answer = page.getByRole('textbox', { name: 'Your answer' });
  await expect(answer).toBeVisible({ timeout: 15_000 });
  await page
    .getByRole('button', { name: /Play sentence|Replay/ })
    .first()
    .click();
  await answer.fill('the truth about productivity');
  await page.getByRole('button', { name: 'Check' }).click();
  await expect(page.getByText('You wrote')).toBeVisible();
  await expect(page.getByRole('button', { name: 'Next sentence' })).toBeVisible();
  await shot(page, info, 'dictation-result', false);
  // On to the next sentence: a fresh answer box, the page still working.
  await page.getByRole('button', { name: 'Next sentence' }).click();
  await expect(answer).toBeVisible();
  await expect(answer).toHaveValue('');
  expect(errors).toEqual([]);
});

test('premium: the notify form tells a preview visitor nothing was sent', async ({ page }) => {
  await page.goto('/premium');
  const email = page.getByRole('textbox', { name: 'Email address' }).first();
  await email.fill('not-an-email');
  await page.getByRole('button', { name: 'Notify me at launch' }).filter({ visible: true }).first().click();
  await expect(page.getByText('Please enter a valid email address.')).toBeVisible();
  await email.fill('learner@example.com');
  await page.getByRole('button', { name: 'Notify me at launch' }).filter({ visible: true }).first().click();
  await expect(page.getByText(/preview site|Thanks!/)).toBeVisible();
  // Never claim "no ads".
  expect(await page.locator('body').innerText()).not.toMatch(/\bno ads\b|không có quảng cáo/i);
});

test('settings: theme switch is kept after a reload; language goes to /vi', async ({ page }) => {
  await page.goto('/settings');
  await page.getByRole('radio', { name: /Light/ }).click();
  await expect(page.locator('html')).toHaveClass(/t-light/);
  await page.reload();
  await expect(page.locator('html')).toHaveClass(/t-light/);
  await page.getByRole('radio', { name: /Dark/ }).click();
  await expect(page.locator('html')).toHaveClass(/t-dark/);
  await page
    .getByRole('link', { name: /Tiếng Việt/ })
    .first()
    .click();
  await expect(page).toHaveURL(/\/vi\/settings$/);
  await expect(page.locator('html')).toHaveAttribute('lang', 'vi');
  // The pick is remembered: opening the site again starts in Vietnamese, until English is picked.
  // The redirect replaces the page mid-load, so wait only for the first response.
  await page.goto('/', { waitUntil: 'commit' }).catch(() => {});
  await expect(page).toHaveURL(/\/vi$/);
  await expect(page.locator('html')).toHaveAttribute('lang', 'vi');
  await page.goto('/vi/settings');
  await page.getByRole('group', { name: 'Ngôn ngữ của trang' }).getByRole('link', { name: 'English' }).click();
  await expect(page).toHaveURL(/^[a-z]+:\/\/[^/]+\/settings$/);
  await page.goto('/');
  await expect(page.locator('html')).toHaveAttribute('lang', 'en');
});

test('navigation: menu or sidebar reaches the main pages', async ({ page }) => {
  await page.goto('/');
  for (const [name, url] of [
    ['Clips', /\/clips$/],
    ['Words', /\/words$/],
    ['Home', /\/$/],
  ] as const) {
    let link = page.getByRole('link', { name, exact: true }).filter({ visible: true });
    if (!(await link.count())) {
      await page.getByRole('button', { name: 'Open menu' }).filter({ visible: true }).first().click();
      link = page.getByRole('link', { name, exact: true }).filter({ visible: true });
    }
    await link.first().click();
    await expect(page).toHaveURL(url);
  }
});
