import { expect, test, type Page } from '@playwright/test';

// YouTube media hosts are never needed for the pages to work (and are blocked in CI).
test.beforeEach(async ({ page }) => {
  await page.route(/ytimg\.com|ggpht\.com|youtube/, (r) => r.abort());
});

async function noHorizontalScroll(page: Page) {
  const { sw, vw } = await page.evaluate(() => ({ sw: document.documentElement.scrollWidth, vw: window.innerWidth }));
  expect(sw).toBeLessThanOrEqual(vw);
}

test('landing page (English)', async ({ page }) => {
  await page.goto('/');
  await expect(page).toHaveTitle(/Solo Tube/);
  await expect(page.locator('html')).toHaveAttribute('lang', 'en');
  await expect(page.getByRole('heading', { level: 1 })).toContainText('Learn English from the videos');
  for (const id of ['features', 'how', 'levels', 'pricing', 'faq']) await expect(page.locator(`#${id}`)).toBeAttached();
  await expect(page.getByRole('table')).toContainText('20 a day');
  await expect(page.locator('#pricing')).toContainText('399.000đ');
  await expect(page.locator('#pricing')).toContainText('599.000đ');
  await expect(page.locator('#pricing')).toContainText('7-day free trial');
  await expect(page.locator('link[rel="alternate"][hreflang="vi"]')).toHaveAttribute('href', /\/vi$/);
  await expect(page.locator('script[type="application/ld+json"]').first()).toBeAttached();
  for (const href of ['/privacy', '/terms', '/support', '/delete-account']) await expect(page.locator(`footer a[href="${href}"]`)).toBeVisible();
  await noHorizontalScroll(page);
});

test('hero demo: tapping a word shows its meaning', async ({ page }) => {
  await page.goto('/');
  const demo = page.getByRole('figure');
  await expect(demo.getByRole('group')).toContainText('năng suất');
  await demo.getByRole('button', { name: 'insight', exact: true }).first().click();
  await expect(demo.getByRole('group', { name: 'insight' })).toContainText('sự thấu hiểu');
  await demo.getByRole('button', { name: 'Save word' }).click();
  await expect(demo.getByRole('button', { name: 'Saved' })).toHaveAttribute('aria-pressed', 'true');
});

test('FAQ answers open', async ({ page }) => {
  await page.goto('/');
  const q = page.locator('#faq details').first();
  await q.locator('summary').click();
  await expect(q).toHaveAttribute('open', '');
  await expect(q).toContainText('20 word translations');
});

test('landing page (Vietnamese)', async ({ page }) => {
  await page.goto('/vi');
  await expect(page.locator('html')).toHaveAttribute('lang', 'vi');
  await expect(page.getByRole('heading', { level: 1 })).toContainText('Học tiếng Anh');
  await expect(page.locator('#pricing')).toContainText('Dùng thử miễn phí 7 ngày');
  await page.getByRole('link', { name: 'English' }).click();
  await expect(page).toHaveURL(/\/$/);
  await noHorizontalScroll(page);
});

test('theme toggle switches and persists', async ({ page }) => {
  await page.emulateMedia({ colorScheme: 'dark' });
  await page.goto('/');
  const html = page.locator('html');
  await page.getByRole('button', { name: 'Switch to light mode' }).click();
  await expect(html).toHaveAttribute('data-theme', 'light');
  const bg = await page.evaluate(() => getComputedStyle(document.body).backgroundColor);
  expect(bg).toBe('rgb(255, 255, 255)');
  await page.reload();
  await expect(html).toHaveAttribute('data-theme', 'light');
});

test('video page is server-rendered with transcript and JSON-LD', async ({ page }) => {
  await page.goto('/videos/FbSNfj2S6Pw');
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('5 Essential Tips for Long-Lasting Productivity');
  await expect(page.locator('ol li').filter({ hasText: 'the truth about productivity' }).first()).toBeVisible();
  await expect(page.locator('[lang="vi"]').first()).toBeAttached();
  const ld = await page.locator('script[type="application/ld+json"]').allTextContents();
  const video = ld.map((s) => JSON.parse(s)).find((x) => x['@type'] === 'VideoObject');
  expect(video.embedUrl).toBe('https://www.youtube-nocookie.com/embed/FbSNfj2S6Pw');
  await expect(page.getByRole('link', { name: /Open in Solo Tube/ })).toHaveAttribute('href', /\/watch\/FbSNfj2S6Pw$/);
  await expect(page.locator('meta[property="og:image"]')).toHaveAttribute('content', /opengraph-image/);
  await expect(page.locator('link[rel="canonical"]')).toHaveAttribute('href', /\/videos\/FbSNfj2S6Pw$/);
  await noHorizontalScroll(page);
});

test('channel and topic pages', async ({ page }) => {
  await page.goto('/channels/UCBJycsmduvYEL83R_U4JriQ');
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Learn English with Marques Brownlee');
  await expect(page.locator('article')).toHaveCount(2);
  await page.getByRole('link', { name: 'Is Motorola... Back?' }).click();
  await expect(page).toHaveURL(/\/videos\/m4sSThxGQL4$/);

  await page.goto('/topics/tech');
  await expect(page.getByRole('heading', { level: 1 })).toContainText('Tech & AI');
  await expect(page.getByRole('link', { name: 'Tech & AI' }).first()).toBeVisible();
  await noHorizontalScroll(page);
});

test('legal pages render', async ({ page }) => {
  for (const [path, heading, text] of [
    ['/privacy', 'Privacy Policy', 'Firebase Authentication'],
    ['/terms', 'Terms of Service', 'Google Play'],
    ['/support', 'Support', 'Restore purchase'],
    ['/delete-account', 'Delete your Solo Tube account', 'Delete account and data'],
  ] as const) {
    await page.goto(path);
    await expect(page.getByRole('heading', { level: 1 })).toHaveText(heading);
    await expect(page.locator('main')).toContainText(text);
  }
  await page.goto('/privacy');
  await expect(page.locator('a[href="https://www.youtube.com/t/terms"]')).toBeVisible();
  await expect(page.locator('a[href="https://policies.google.com/privacy"]')).toBeVisible();
});

test('unknown pages are 404', async ({ page }) => {
  expect((await page.goto('/videos/AAAAAAAAAAA'))?.status()).toBe(404);
  expect((await page.goto('/channels/UCxxxxxxxxxxxxxxxxxxxxxx'))?.status()).toBe(404);
  const res = await page.goto('/no-such-page');
  expect(res?.status()).toBe(404);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('This page isn’t here');
});

test('robots, sitemap and OG image', async ({ request }) => {
  const robots = await (await request.get('/robots.txt')).text();
  expect(robots).toContain('Sitemap:');
  const sitemap = await (await request.get('/sitemap.xml')).text();
  expect(sitemap).toContain('/videos/FbSNfj2S6Pw</loc>');
  expect(sitemap).toContain('/topics/tech</loc>');
  expect(sitemap).toContain('hreflang="vi"');
  const html = await (await request.get('/videos/FbSNfj2S6Pw')).text();
  const og = /property="og:image" content="[^"]*(\/videos\/FbSNfj2S6Pw\/opengraph-image[^"]*)"/.exec(html)?.[1];
  expect(og).toBeTruthy();
  const img = await request.get(og!.replace(/&amp;/g, '&'));
  expect(img.headers()['content-type']).toBe('image/png');
});

test('keyboard users can skip to content', async ({ page, isMobile }) => {
  test.skip(isMobile, 'keyboard navigation');
  await page.goto('/');
  await page.keyboard.press('Tab');
  const skip = page.getByRole('link', { name: 'Skip to content' });
  await expect(skip).toBeFocused();
  await expect(skip).toBeInViewport();
});
