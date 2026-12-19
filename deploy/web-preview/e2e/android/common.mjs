// Shared by the Android lanes (native app on the emulator, web app in Chrome with
// an Android profile): how "YouTube UI visible over the player" is decided.
//
// At each player checkpoint the YouTube embed frame lists the UI elements YouTube
// itself is showing right now (rendered, opacity > 0.1; same rules as sim-gate.mjs).
// The screen is captured twice, as is and with the player iframe hidden. If the two
// differ inside an element's box, that element shows through the app's mask.
import { PNG } from 'pngjs';
import fs from 'node:fs';

export const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
export const within = (p, ms = 15000, what = 'call') => {
  let timer;
  return Promise.race([p, new Promise((_, rej) => { timer = setTimeout(() => rej(new Error(`${what} timed out after ${ms} ms`)), ms); })])
    .finally(() => clearTimeout(timer));
};
const T0 = Date.now();
export const log = (m) => console.log(`[${String(Math.round((Date.now() - T0) / 1000)).padStart(4)}s] ${m}`);
export const R3 = (n) => Math.round(n * 1000) / 1000;

// Body of a function that runs inside the YouTube embed frame. Returns the YouTube
// UI elements shown now, whether an ad is showing and YouTube's error text.
export const SHOWN_UI = `
  const vw = innerWidth, vh = innerHeight, out = [];
  const skip = /ytp-(gradient|spinner|tooltip|contextmenu|popup|settings-menu|storyboard|bezel|player-content|chrome-controls|svg-shadow)/;
  for (const el of document.querySelectorAll('[class*="ytp-"], [class*="ytm"], [class*="ytSpec"], a, button')) {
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
    out.push({ tag: el.tagName.toLowerCase(), cls: cls.slice(0, 90), text: text.slice(0, 40),
      x: Math.max(0, r.left), y: Math.max(0, r.top),
      w: Math.min(vw, r.right) - Math.max(0, r.left), h: Math.min(vh, r.bottom) - Math.max(0, r.top) });
  }
  const adEl = document.querySelector('.ad-showing, .ad-interrupting, [class*="ytp-ad-"], [class*="ytmAd"], [class*="AdBadge"], [class*="ad-badge"]');
  let ad = false;
  if (document.querySelector('.ad-showing, .ad-interrupting')) ad = true;
  else if (adEl) { const r = adEl.getBoundingClientRect(); const cs = getComputedStyle(adEl); ad = r.width > 0 && r.height > 0 && cs.display !== 'none' && cs.visibility !== 'hidden'; }
  const errEl = document.querySelector('[class*="ErrorScreen"], [class*="error-screen"], .ytp-error, [class*="rrorContent"]');
  const err = errEl && errEl.getBoundingClientRect().width > 0 ? (errEl.innerText || '').replace(/\\s+/g, ' ').trim().slice(0, 160) : '';
  const root = document.querySelector('.html5-video-player');
  return { els: out, vw, vh, ad, err, adCls: adEl ? String(adEl.className.baseVal ?? adEl.className).slice(0, 80) : '',
    playerCls: root ? String(root.className).slice(0, 300) : '' };`;

// Mean colour difference and share of changed pixels between two screenshots inside
// a box given in screen pixels.
export function diffInBox(a, b, box) {
  const x0 = Math.floor(box.x + 2), y0 = Math.floor(box.y + 2);
  const x1 = Math.ceil(box.x + box.w - 2), y1 = Math.ceil(box.y + box.h - 2);
  let n = 0, changed = 0, sum = 0;
  for (let y = Math.max(0, y0); y < Math.min(a.height, b.height, y1); y++) {
    for (let x = Math.max(0, x0); x < Math.min(a.width, b.width, x1); x++) {
      const i = (y * a.width + x) * 4, j = (y * b.width + x) * 4;
      const d = (Math.abs(a.data[i] - b.data[j]) + Math.abs(a.data[i + 1] - b.data[j + 1]) + Math.abs(a.data[i + 2] - b.data[j + 2])) / 3;
      sum += d; n++; if (d > 24) changed++;
    }
  }
  return n ? { mean: sum / n, changedFrac: changed / n } : { mean: 0, changedFrac: 0 };
}
// The leak rule (same thresholds as sim-gate.mjs and yt-chrome.mjs).
export const isLeak = (d) => d.changedFrac > 0.15 && d.mean > 6;

// Prints a screenshot into the job log as one line: `E2E_SHOT <name> <base64 png>`,
// downscaled by `div` and optionally cropped to [top, bottom) screen pixels.
export function printShot(name, png, { div = 3, top = 0, bottom = 0 } = {}) {
  try {
    const a = PNG.sync.read(png);
    const y0 = Math.max(0, Math.floor(top)), y1 = Math.min(a.height, Math.ceil(bottom || a.height));
    const o = new PNG({ width: Math.floor(a.width / div), height: Math.floor((y1 - y0) / div) });
    for (let y = 0; y < o.height; y++) for (let x = 0; x < o.width; x++) {
      const i = ((y0 + y * div) * a.width + x * div) * 4, j = (y * o.width + x) * 4;
      o.data[j] = a.data[i]; o.data[j + 1] = a.data[i + 1]; o.data[j + 2] = a.data[i + 2]; o.data[j + 3] = 255;
    }
    console.log(`E2E_SHOT ${name} ${PNG.sync.write(o).toString('base64')}`);
  } catch (e) { log(`could not print ${name}: ${e.message}`); }
}

export function mkOut(dir) { fs.mkdirSync(dir, { recursive: true }); return dir; }

// Decides which of YouTube's shown elements are visible through the app's mask.
// Screens are captured as is (A), with the YouTube iframe hidden (B) and as is again
// (A2). An element leaks if its box differs between A and B *and* between A2 and B.
// The app's own UI can change between captures (controls fading out, the mask
// switching): such a box differs between A and A2 too. Then the triple is taken
// again (up to 3 times); a box that never settles counts as leaking only if it
// differed from B in every attempt.
//   els: [{...}], toBox(el) -> box in screen pixels of the captures
//   capture() -> PNG buffer, hide()/unhide() the YouTube iframe
export async function leakCheck(els, toBox, capture, hide, unhide) {
  const leakEvery = new Set(els.map((_, i) => i));
  const leakStable = new Set();
  let aPng, bPng, attempts = 0, unsettled = [];
  for (; attempts < 3; attempts++) {
    if (attempts) await sleep(500);
    aPng = await capture();
    await hide();
    try { await sleep(200); bPng = await capture(); } finally { await unhide(); }
    await sleep(150);
    const a2Png = await capture();
    const a = PNG.sync.read(aPng), b = PNG.sync.read(bPng), a2 = PNG.sync.read(a2Png);
    unsettled = [];
    els.forEach((el, i) => {
      const box = toBox(el);
      const d1 = diffInBox(a, b, box), d2 = diffInBox(a2, b, box), d0 = diffInBox(a, a2, box);
      const leak = isLeak(d1) && isLeak(d2);
      el.diff = Math.round(Math.min(d1.changedFrac, d2.changedFrac) * 100);
      if (!leak) leakEvery.delete(i);
      if (isLeak(d0)) unsettled.push(i);
      else if (leak) leakStable.add(i);
    });
    if (!unsettled.some((i) => leakEvery.has(i))) break;
  }
  const leaks = new Set([...leakStable, ...leakEvery]);
  return { leaks, aPng, bPng, attempts: attempts + 1 };
}
