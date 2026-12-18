// Shared helpers of the web-preview deploy gates (yt-chrome.mjs, yt-features.mjs).
import { devices } from 'playwright';
import { PNG } from 'pngjs';
import fs from 'node:fs';

export const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// Runs inside the YouTube embed frame: YouTube UI elements it is showing now.
export function shownYoutubeUi() {
  const vw = innerWidth, vh = innerHeight, out = [];
  const skip = /ytp-(gradient|spinner|tooltip|contextmenu|popup|settings-menu|storyboard|bezel|iv-|ad-|player-content|chrome-controls|svg-shadow)/;
  for (const el of document.querySelectorAll('[class*="ytp-"], a, button')) {
    const cls = typeof el.className === 'string' ? el.className : (el.className && el.className.baseVal) || '';
    if (skip.test(cls)) continue;
    const r = el.getBoundingClientRect();
    if (r.width < 8 || r.height < 8) continue;
    if (r.width * r.height > 0.5 * vw * vh) continue; // containers, the video itself
    if (r.right <= 0 || r.bottom <= 0 || r.left >= vw || r.top >= vh) continue;
    let e = el, op = 1, shown = true;
    while (e && e.nodeType === 1) {
      const cs = getComputedStyle(e);
      if (cs.display === 'none' || cs.visibility === 'hidden') { shown = false; break; }
      op *= parseFloat(cs.opacity || '1');
      e = e.parentElement;
    }
    if (!shown || op < 0.1) continue;
    const text = (el.innerText || '').trim();
    const gfx = el.matches('svg,img') || el.querySelector('svg,img') || getComputedStyle(el).backgroundImage !== 'none';
    if (!text && !gfx) continue;
    out.push({ cls: cls.slice(0, 90), text: text.slice(0, 40),
      x: Math.max(0, r.left), y: Math.max(0, r.top),
      w: Math.min(vw, r.right) - Math.max(0, r.left), h: Math.min(vh, r.bottom) - Math.max(0, r.top) });
  }
  return out;
}

export function diffInBox(a, b, box, scale) {
  const x0 = Math.floor((box.x + 2) * scale), y0 = Math.floor((box.y + 2) * scale);
  const x1 = Math.ceil((box.x + box.w - 2) * scale), y1 = Math.ceil((box.y + box.h - 2) * scale);
  let sum = 0, n = 0, changed = 0;
  for (let y = Math.max(0, y0); y < Math.min(a.height, y1); y++) {
    for (let x = Math.max(0, x0); x < Math.min(a.width, x1); x++) {
      const i = (y * a.width + x) * 4;
      const d = (Math.abs(a.data[i] - b.data[i]) + Math.abs(a.data[i + 1] - b.data[i + 1]) + Math.abs(a.data[i + 2] - b.data[i + 2])) / 3;
      sum += d; n++; if (d > 24) changed++;
    }
  }
  return n ? { mean: sum / n, changedFrac: changed / n } : { mean: 0, changedFrac: 0 };
}

// A browser context with an iPhone profile and a learner who finished onboarding.
// With E2E_FAKE_YOUTUBE=1 the YouTube player is a local stand-in (fake-youtube.mjs).
export async function iphoneContext(browser) {
  const ctx = await browser.newContext({ ...devices['iPhone 13'] });
  if (process.env.E2E_FAKE_YOUTUBE === '1') await (await import('./fake-youtube.mjs')).installFakeYoutube(ctx);
  await ctx.addInitScript(() => {
    localStorage.setItem('flutter.onboarded', 'true');
    localStorage.setItem('flutter.native_lang', '"vi"');
    localStorage.setItem('flutter.topics', '["1","2","3"]');
  });
  return ctx;
}

export const isYoutubeEmbed = (f) => /youtube(-nocookie)?\.com\/embed\//.test(f.url());

// Returns check(label): screenshots the page, and fails (pushes to `failures`) if
// any UI element YouTube is showing in frame `yt` is visible through the app, i.e.
// the page looks different there with the player iframe hidden. `hideIframe(bool)`
// hides / shows the player's iframe in the page.
export function chromeChecker({ page, yt, hideIframe, prefix, out, keyShots, failures, notes }) {
  let shot = 0;
  return async function check(label) {
    const ui = await yt.evaluate(shownYoutubeUi).catch((e) => { notes.push(`${prefix} ${label}: frame eval failed ${e}`); return []; });
    const fb = await (await yt.frameElement()).boundingBox();
    const name = `${prefix}-${String(++shot).padStart(2, '0')}-${label}`;
    const aBuf = await page.screenshot({ path: `${out}/${name}.png` });
    const logShot = async () => {
      // Small JPEG in the log: CI artifacts are not always reachable for review.
      const j = await page.screenshot({ type: 'jpeg', quality: 45, scale: 'css' });
      console.log(`E2E_SHOT ${name} ${j.toString('base64')}`);
    };
    if (keyShots.test(label)) await logShot();
    if (!ui.length || !fb) return;
    await hideIframe(true);
    const bBuf = await page.screenshot();
    await hideIframe(false);
    const a = PNG.sync.read(aBuf), b = PNG.sync.read(bBuf);
    const scale = a.width / page.viewportSize().width;
    const leaks = [];
    for (const el of ui) {
      const pb = { x: fb.x + el.x, y: fb.y + el.y, w: el.w, h: el.h };
      const d = diffInBox(a, b, pb, scale);
      if (d.changedFrac > 0.15 && d.mean > 6) leaks.push(`${el.cls || el.text} (${Math.round(d.changedFrac * 100)}% visible)`);
    }
    if (leaks.length) {
      failures.push(`${name}: YouTube UI visible: ${[...new Set(leaks)].slice(0, 6).join('; ')}`);
      fs.writeFileSync(`${out}/${name}-LEAK.png`, aBuf);
      if (!keyShots.test(label)) await logShot();
    }
  };
}

// check() at each delay (ms after the call): at('start', 300, 1200) checks
// 'start-300ms' and 'start-1200ms'.
export const checkAt = (check) => async (label, ...delays) => {
  let t = 0;
  for (const d of delays) { await sleep(d - t); t = d; await check(`${label}-${d}ms`); }
};
