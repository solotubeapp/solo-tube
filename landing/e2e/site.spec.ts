import { mkdirSync, writeFileSync } from 'node:fs';
import { expect, test, type Page, type TestInfo } from '@playwright/test';

// Full-page screenshots for the human/independent review, one folder per run.
const SHOTS = process.env.E2E_SHOTS_DIR ?? 'e2e-shots';

// Thumbnails come from YouTube's image CDN; the page must work (no broken layout, no
// errors) even when it is blocked, so every run blocks it and checks the fallback.
test.beforeEach(async ({ page }) => {
  await page.route(/ytimg\.com|ggpht\.com|youtube/, (r) => r.abort());
});

const errorsOf = (page: Page) => {
  const errors: string[] = [];
  page.on('pageerror', (e) => errors.push(e.message));
  page.on('console', (m) => {
    if (m.type() === 'error' && !/ytimg|ggpht|youtube|ERR_FAILED|blocked/i.test(m.text())) errors.push(m.text());
  });
  return errors;
};

async function noHorizontalScroll(page: Page) {
  const { sw, vw } = await page.evaluate(() => ({ sw: document.documentElement.scrollWidth, vw: document.documentElement.clientWidth }));
  expect(sw, 'page is wider than the screen').toBeLessThanOrEqual(vw);
}

/** Elements that stick out past the right edge (a cut-off button, a wide table…). */
async function offscreen(page: Page) {
  return page.evaluate(() => {
    const vw = document.documentElement.clientWidth;
    const out: string[] = [];
    for (const el of Array.from(document.querySelectorAll<HTMLElement>('main *, header *, footer *'))) {
      const r = el.getBoundingClientRect();
      if (!r.width || !r.height) continue;
      if (getComputedStyle(el).visibility === 'hidden') continue;
      if (el.closest('[aria-hidden="true"], [data-scroll-x]')) continue;
      if (r.right > vw + 1 || r.left < -1) out.push(`${el.tagName.toLowerCase()}.${el.className}`.slice(0, 80));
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

for (const [path, lang, h1] of [
  ['/', 'en', 'Learn English from videos you actually want to watch.'],
  ['/vi', 'vi', 'Học tiếng Anh'],
] as const) {
  test(`landing page ${path}`, async ({ page }, info) => {
    const errors = errorsOf(page);
    await page.goto(path);
    await expect(page.locator('html')).toHaveAttribute('lang', lang);
    await expect(page).toHaveTitle(/Solo Tube/);
    await expect(page.getByRole('heading', { level: 1 })).toContainText(h1);
    for (const id of ['features', 'how', 'levels', 'pricing', 'faq', 'download']) await expect(page.locator(`#${id}`)).toBeAttached();
    await expect(page.locator('link[rel="alternate"][hreflang="vi"]')).toHaveAttribute('href', /\/vi$/);
    await expect(page.locator('script[type="application/ld+json"]')).toHaveCount(1);
    await expect(page.locator('#pricing')).toContainText('599.000đ');
    await expect(page.locator('#pricing')).toContainText('399.000đ');
    // Never claim "no ads": only "Solo Tube adds no ads" / "Solo Tube không thêm quảng cáo".
    expect(await page.locator('body').innerText()).not.toMatch(/(?<!adds )\bno ads\b|không có quảng cáo/i);

    // Click with a mouse, Tap on touch screens.
    const how = page.locator('#how h2');
    const touch = await isTouch(page);
    if (lang === 'en') expect(await how.evaluate((e) => (e as HTMLElement).innerText.replace(/\s+/g, ' ').trim())).toBe(touch ? 'Watch. Tap. Remember.' : 'Watch. Click. Remember.');

    await page.evaluate(() => window.scrollTo(0, document.body.scrollHeight));
    await page.evaluate(() => window.scrollTo(0, 0));
    expect(await offscreen(page)).toEqual([]);
    await noHorizontalScroll(page);
    await shot(page, info, `landing${path === '/' ? '-en' : '-vi'}`);
    expect(errors).toEqual([]);
  });
}

test('the menu opens, links close it, Escape closes it', async ({ page }, info) => {
  await page.goto('/');
  const menuBtn = page.locator('button[aria-controls="landing-menu"]');
  if (!(await menuBtn.isVisible())) {
    // Wide screens: section links sit in the top bar.
    await page.getByRole('navigation', { name: 'Sections' }).getByRole('link', { name: 'Pricing' }).click();
    await expect(page).toHaveURL(/#pricing$/);
    await expect(page.locator('#pricing')).toBeInViewport();
    return;
  }
  await menuBtn.click();
  const menu = page.getByRole('dialog');
  await expect(menu).toBeVisible();
  await expect(page.getByRole('button', { name: 'Close menu' })).toBeFocused();
  await shot(page, info, 'menu-open', false);
  await menu.getByRole('link', { name: 'Pricing' }).click();
  await expect(menu).toBeHidden();
  await expect(page.locator('#pricing')).toBeInViewport();
  await menuBtn.click();
  await expect(menu).toBeVisible();
  await page.keyboard.press('Escape');
  await expect(menu).toBeHidden();
  await expect(menuBtn).toBeFocused();
});

async function openMenuIfNeeded(page: Page, name: string) {
  if (await page.getByRole('button', { name }).filter({ visible: true }).count()) return;
  await page.locator('button[aria-controls="landing-menu"]').click();
}

test('theme toggle switches and survives a reload', async ({ page }, info) => {
  await page.goto('/');
  await openMenuIfNeeded(page, 'Switch to light mode');
  await expect(page.locator('html')).toHaveClass(/t-dark/);
  await page.getByRole('button', { name: 'Switch to light mode' }).filter({ visible: true }).first().click();
  await expect(page.locator('html')).toHaveClass(/t-light/);
  await page.reload();
  await expect(page.locator('html')).toHaveClass(/t-light/);
  await shot(page, info, 'landing-en-light');
  await openMenuIfNeeded(page, 'Switch to dark mode');
  await page.getByRole('button', { name: 'Switch to dark mode' }).filter({ visible: true }).first().click();
  await expect(page.locator('html')).toHaveClass(/t-dark/);
});

test('language switch goes to the other language', async ({ page }) => {
  await page.goto('/');
  const vi = page.getByRole('navigation', { name: 'Language' }).first().getByRole('link', { name: 'VI' });
  if (!(await vi.isVisible())) await page.locator('button[aria-controls="landing-menu"]').click();
  await page.getByRole('link', { name: 'VI' }).filter({ visible: true }).first().click();
  await expect(page).toHaveURL(/\/vi$/);
  await expect(page.locator('html')).toHaveAttribute('lang', 'vi');
});

test('FAQ: first answer open, others open on click', async ({ page }) => {
  await page.goto('/');
  const items = page.locator('#faq details');
  await expect(items).toHaveCount(6);
  await expect(items.first()).toHaveAttribute('open', '');
  const second = items.nth(1);
  await second.locator('summary').click();
  await expect(second).toHaveAttribute('open', '');
  await expect(second).toContainText('No. You can open Solo Tube');
});

test('pricing: picking the 6-month plan selects it', async ({ page }) => {
  await page.goto('/');
  const six = page.locator('#pricing').getByRole('radio', { name: /6 months/ });
  await six.check({ force: true });
  await expect(six).toBeChecked();
  await expect(page.locator('#pricing').getByRole('radio', { name: /12 months/ })).not.toBeChecked();
});

test('notify form: rejects a bad email, is honest on the preview site', async ({ page }) => {
  await page.goto('/');
  const form = page.locator('#pricing form');
  await form.getByRole('textbox').fill('not-an-email');
  await form.getByRole('button').click();
  await expect(form.getByRole('status')).toContainText('valid email');
  await form.getByRole('textbox').fill('learner@example.com');
  await form.getByRole('button').click();
  await expect(form.getByRole('status')).toContainText(/preview site|Thanks|Couldn’t send/);
});

test('pronunciation chips load their audio', async ({ page }) => {
  await page.goto('/');
  const chip = page.locator('button[aria-pressed]').first();
  await chip.scrollIntoViewIfNeeded();
  const audio = page.waitForResponse((r) => r.url().includes('/demo/') && r.url().endsWith('.mp3'));
  await chip.click();
  expect((await audio).status()).toBeLessThan(400);
});

test('"Open Solo Tube" points at the web app', async ({ page }) => {
  await page.goto('/');
  const open = page.getByRole('link', { name: /Open Solo Tube|^Open$/ }).first();
  await expect(open).toHaveAttribute('href', /^https:\/\//);
});

for (const path of ['/privacy', '/terms', '/support', '/delete-account']) {
  test(`legal page ${path}`, async ({ page }, info) => {
    const errors = errorsOf(page);
    await page.goto(path);
    await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
    await noHorizontalScroll(page);
    if (path === '/privacy') await shot(page, info, 'privacy');
    expect(errors).toEqual([]);
  });
}

test('unknown pages show the 404 page', async ({ page }) => {
  const res = await page.goto('/does-not-exist');
  expect(res?.status()).toBe(404);
  await expect(page.getByRole('link', { name: /home|trang chủ|Solo Tube/i }).first()).toBeVisible();
});

/** The top of a section is not hidden under the sticky header. */
async function belowHeader(page: Page, selector: string) {
  await expect
    .poll(async () =>
      page.evaluate((sel) => {
        const header = document.querySelector('header')!.getBoundingClientRect().bottom;
        return Math.round(document.querySelector(sel)!.getBoundingClientRect().top - header);
      }, selector),
    )
    .toBeGreaterThanOrEqual(-1);
}

test('"Notify me when the app launches" shows the whole download card, cursor in its email field', async ({ page }) => {
  await page.goto('/');
  await page.locator('a[href="#download"]').first().click();
  await expect(page.locator('#download')).toBeInViewport();
  await belowHeader(page, '#download');
  await expect(page).toHaveURL(/#download$/);
  await page.waitForTimeout(800); // after the smooth scroll: the focus must still be there
  await expect(page.locator('#download-email')).toBeFocused();
});

test('"(tiếng Anh)" in the Vietnamese footer never splits', async ({ page }) => {
  await page.goto('/vi');
  const heights = await page.locator('footer a[hreflang="en"] span span').evaluateAll((els) =>
    els.map((e) => e.getClientRects().length),
  );
  expect(heights.length).toBe(4);
  for (const n of heights) expect(n).toBe(1);
});

test('section links from a legal page go to that section of the landing page', async ({ page }) => {
  await page.goto('/privacy');
  const menuBtn = page.locator('button[aria-controls="landing-menu"]');
  if (await menuBtn.isVisible()) await menuBtn.click();
  await page.getByRole('link', { name: 'Pricing' }).filter({ visible: true }).first().click();
  await expect(page).toHaveURL(/\/#pricing$/);
  await expect(page.locator('#pricing')).toBeInViewport();
  await belowHeader(page, '#pricing');
});

test('phone menu: Back closes it, Tab stays inside it', async ({ page }) => {
  await page.goto('/');
  const menuBtn = page.locator('button[aria-controls="landing-menu"]');
  test.skip(!(await menuBtn.isVisible()), 'wide screens have no menu sheet');
  const url = page.url();
  await menuBtn.click();
  const menu = page.getByRole('dialog');
  await expect(menu).toBeVisible();
  for (let i = 0; i < 12; i++) {
    await page.keyboard.press('Tab');
    expect(await menu.evaluate((m) => m.contains(document.activeElement))).toBe(true);
  }
  await page.goBack();
  await expect(menu).toBeHidden();
  expect(page.url()).toBe(url);
  // a section link: one Back returns to the top of the page, not to an empty menu entry
  await menuBtn.click();
  await menu.getByRole('link', { name: 'FAQ' }).click();
  await expect(page).toHaveURL(/#faq$/);
  await belowHeader(page, '#faq');
  await page.goBack();
  await expect(page).toHaveURL(url);
});

test('touch screens get 44 px targets', async ({ page }) => {
  await page.goto('/');
  test.skip(!(await page.evaluate(() => matchMedia('(pointer: coarse)').matches)), 'mouse devices');
  const small = await page.evaluate(() => {
    const out: string[] = [];
    for (const el of document.querySelectorAll<HTMLElement>('footer a, button[aria-pressed], nav[aria-label="Language"] a')) {
      const r = el.getBoundingClientRect();
      if (!r.width) continue;
      const after = getComputedStyle(el, '::after');
      const extra = after.content !== 'none' ? -2 * parseFloat(after.top || '0') : 0;
      if (r.height + extra < 43.5) out.push(`${el.textContent?.trim()} ${Math.round(r.height + extra)}`);
    }
    return out;
  });
  expect(small).toEqual([]);
});
