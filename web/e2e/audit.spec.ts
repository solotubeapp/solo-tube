import AxeBuilder from '@axe-core/playwright';
import { expect, test, type Page } from '@playwright/test';
import { knownEntry, loadKnown } from '../../qa/known.mjs';
import { CHANNEL, THEME_KEY, VIDEO, errorsOf, fakeYoutube, metaOf, seed } from './matrix-helpers';

// Every page of the web app on every screen of qa/devices.json (playwright.matrix.config.ts).
// Checks that past QA rounds found broken by hand (/mnt/project-files/ci/bug-catalog.md:
// C5 overflow and clipping, C6 page errors, C8 focus, C10 accessibility, C11 tap targets):
//   - no page error, unhandled rejection or console error;
//   - nothing wider than the screen, no control sticking out past an edge;
//   - no button, tab, label or heading with its text cut off;
//   - touch screens: every control at least 24 x 24 px to hit (WCAG 2.2 AA);
//   - keyboard (desktop): Tab never lands in an iframe or on something hidden, and the
//     focused control is on screen and not under the sticky header;
//   - axe (WCAG 2.1 AA: contrast, names, labels, nesting) in dark and light, on one
//     screen per engine.

const ROUTES = [
  '/',
  `/watch/${VIDEO}`,
  '/search?q=productivity',
  `/channel/${CHANNEL}`,
  '/clips',
  '/words',
  '/words/review',
  '/words/dictation',
  '/premium',
  '/library',
  '/history',
  '/saved',
  '/following',
  '/settings',
];
const ALL = [...ROUTES, ...ROUTES.map((r) => (r === '/' ? '/vi' : `/vi${r}`))];
// axe and the keyboard walk on one screen per engine: they don't depend on the size.
const AXE_DEVICES = new Set(['desktop-1440x900', 'pixel-7', 'iphone-15']);
// WCAG 2.2 AA target size (2.5.8): 24 x 24 px. Caption and transcript words are exempt
// (inline text, like links in a sentence).
const MIN_TARGET = 24;
const KNOWN = loadKnown();

/** Problems minus the ones qa/known-issues.json lists (owned, reported, not failing). */
function fresh(found: string[], device: string, step: string, info: { annotations: { type: string; description?: string }[] }) {
  return found.filter((p) => {
    const k = knownEntry(KNOWN, { app: 'web', device, step, problem: p });
    if (k) info.annotations.push({ type: 'known', description: `${p} (${k.why})` });
    return !k;
  });
}

test.beforeEach(async ({ page }) => {
  await fakeYoutube(page);
  await seed(page);
});

async function settle(page: Page) {
  await page.waitForLoadState('networkidle').catch(() => {});
  await page.evaluate(() => document.fonts.ready);
  await page.waitForTimeout(300);
}

/** Problems with the page's layout at this size. */
const layoutProblems = (page: Page) =>
  page.evaluate((minTarget) => {
    const out: string[] = [];
    const vw = document.documentElement.clientWidth;
    if (document.documentElement.scrollWidth > vw + 1) out.push(`page is ${document.documentElement.scrollWidth}px wide on a ${vw}px screen`);
    const name = (el: Element) => `${el.tagName.toLowerCase()}${el.id ? `#${el.id}` : ''}.${String((el as HTMLElement).className || '').split(' ')[0]} "${(el.textContent || el.getAttribute('aria-label') || '').trim().slice(0, 30)}"`;
    const visible = (el: HTMLElement) => {
      const r = el.getBoundingClientRect();
      const cs = getComputedStyle(el);
      return r.width > 0 && r.height > 0 && cs.visibility !== 'hidden' && cs.display !== 'none' && Number(cs.opacity) > 0.05 && !el.closest('[aria-hidden="true"],[inert]');
    };
    // Rows that scroll sideways on purpose (chips, shelves) clip their children.
    const inScroller = (el: HTMLElement) => {
      for (let p = el.parentElement; p && p !== document.body; p = p.parentElement) {
        const ox = getComputedStyle(p).overflowX;
        if (ox === 'auto' || ox === 'scroll' || ox === 'hidden' || ox === 'clip') return true;
      }
      return false;
    };
    const controls = Array.from(document.querySelectorAll<HTMLElement>('button, a[href], [role="button"], [role="tab"], input, select, textarea, label, h1, h2'));
    for (const el of controls) {
      if (!visible(el)) continue;
      const r = el.getBoundingClientRect();
      const cs = getComputedStyle(el);
      if (cs.position !== 'fixed' && !inScroller(el) && (r.right > vw + 1 || r.left < -1)) out.push(`${name(el)} sticks out of the screen (${Math.round(r.left)}..${Math.round(r.right)} of ${vw})`);
      // Cut-off text: a control that clips its own text. Titles that are meant to be
      // clamped carry a class with "clamp" or data-may-truncate.
      const clips = cs.overflow !== 'visible' || cs.textOverflow === 'ellipsis' || cs.webkitLineClamp !== 'none';
      const meant = el.closest('[data-may-truncate]') || /clamp|ellipsis|truncate/i.test(String(el.className));
      const srOnly = el.clientWidth <= 1 && el.clientHeight <= 1; // visually hidden text for screen readers
      if (clips && !meant && !srOnly && el.matches('button, [role="button"], [role="tab"], label, h1, h2') && (el.scrollWidth > el.clientWidth + 1 || el.scrollHeight > el.clientHeight + 2) && el.clientWidth > 0) {
        out.push(`${name(el)} cuts its text (${el.scrollWidth}x${el.scrollHeight} in ${el.clientWidth}x${el.clientHeight})`);
      }
    }
    if (matchMedia('(pointer: coarse)').matches) {
      // Buttons and other controls; plain text links (titles, channel names in cards) are
      // text, exempt like links in a sentence.
      for (const el of Array.from(document.querySelectorAll<HTMLElement>('button, a.btn, [role="button"], [role="tab"], [role="switch"], input[type="checkbox"], select'))) {
        if (!visible(el) || el.closest('p, li > p, [data-word]') || el.matches('[data-word]')) continue; // words and links in running text are exempt (WCAG 2.5.8)
        const r = el.getBoundingClientRect();
        if (r.bottom < 0 || r.top > innerHeight * 3) continue;
        if (r.width < minTarget - 0.5 || r.height < minTarget - 0.5) out.push(`${name(el)} is ${Math.round(r.width)}x${Math.round(r.height)} px to tap (at least ${minTarget}x${minTarget})`);
      }
    }
    return [...new Set(out)];
  }, MIN_TARGET);

for (const path of ALL) {
  test(`page ${path}: layout, errors, targets`, async ({ page }, info) => {
    const errors = errorsOf(page);
    const res = await page.goto(path);
    expect(res?.status(), 'HTTP status').toBeLessThan(400);
    await settle(page);
    const layout = (await layoutProblems(page)).map((p) => `${path}: ${p}`);
    // Known ones out first, then at most 25 shown (a long list is one cause, many times).
    expect.soft(fresh(layout, metaOf(info).device, 'layout', info).slice(0, 25), 'layout problems').toEqual([]);
    expect(errors, 'errors on the page').toEqual([]);
  });
}

test('keyboard: Tab never reaches an iframe or a hidden control, and the focus is on screen', async ({ page }, info) => {
  const { device, kind } = metaOf(info);
  test.skip(kind !== 'desktop' || !AXE_DEVICES.has(device), 'keyboard walk: desktop, one size per engine');
  for (const path of ['/', `/watch/${VIDEO}`, '/words', '/settings', '/premium']) {
    await page.goto(path);
    await settle(page);
    const problems: string[] = [];
    for (let i = 0; i < 40; i++) {
      await page.keyboard.press('Tab');
      const p = await page.evaluate(() => {
        const el = document.activeElement as HTMLElement | null;
        if (!el || el === document.body) return null;
        const label = `${el.tagName.toLowerCase()} "${(el.textContent || el.getAttribute('aria-label') || '').trim().slice(0, 30)}"`;
        if (el.tagName === 'IFRAME') return `Tab focused an iframe (${el.getAttribute('title')})`;
        const r = el.getBoundingClientRect();
        if (r.width === 0 || r.height === 0 || getComputedStyle(el).visibility === 'hidden') return `Tab focused something hidden: ${label}`;
        if (r.bottom <= 0 || r.top >= innerHeight) return `Tab focused something off screen: ${label}`;
        const hit = document.elementFromPoint(Math.min(innerWidth - 1, Math.max(0, r.x + r.width / 2)), Math.min(innerHeight - 1, Math.max(0, r.y + Math.min(r.height / 2, 8))));
        if (hit && hit !== el && !el.contains(hit) && !hit.contains(el)) {
          const top = hit.closest('header, [role="banner"], nav');
          if (top && !top.contains(el)) return `the focused ${label} is under the sticky header`;
        }
        return null;
      });
      if (p) problems.push(`${path}: ${p}`);
    }
    expect.soft(fresh([...new Set(problems)], device, 'keyboard', info), `keyboard on ${path}`).toEqual([]);
  }
});

for (const theme of ['dark', 'light'] as const) {
  test(`accessibility (axe, ${theme})`, async ({ page }, info) => {
    test.skip(!AXE_DEVICES.has(metaOf(info).device), 'axe: one screen per engine');
    await page.addInitScript(([k, t]) => localStorage.setItem(k, t), [THEME_KEY, theme] as const);
    for (const path of ['/', `/watch/${VIDEO}`, '/search?q=productivity', `/channel/${CHANNEL}`, '/clips', '/words', '/words/review', '/words/dictation', '/premium', '/library', '/settings', '/vi']) {
      await page.goto(path);
      await settle(page);
      const r = await new AxeBuilder({ page })
        .withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa'])
        // The YouTube frame is YouTube's (the stand-in here).
        .exclude('iframe')
        .analyze();
      const found = r.violations.map((v) => `${path}: ${v.id} (${v.impact}): ${v.nodes.slice(0, 3).map((n) => n.target.join(' ')).join(' | ')}`);
      expect.soft(fresh(found, metaOf(info).device, `axe-${theme}`, info), `axe ${theme} ${path}`).toEqual([]);
    }
  });
}

