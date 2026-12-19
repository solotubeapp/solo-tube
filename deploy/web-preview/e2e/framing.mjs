// Framing matrix for the app's web build (Flutter): on every screen of qa/devices.json
// (phones, iPad portrait/landscape, desktop windows from 800 px to 3440 px wide) the
// video must show whole and 16:9, with no black bands, inline, in fullscreen and after
// turning a phone sideways. YouTube's embed is replaced by the test card of
// qa/testcard.mjs (coloured edge stripes), and each screenshot is measured
// (Quoc, 2026-12-19, after crops and side bars on desktop windows slipped through).
//
// Steps per device:
//   watch       the Watch page, playing, controls hidden: the player box hugs the video
//               (bands <= MAX_BAND), all four edges whole, 16:9.
//   fullscreen  the app's Fullscreen button: the video fills the screen on one axis,
//               centred (black only on the other axis), edges whole, 16:9.
//   rotate      phones and tablets only: the device turned while watching.
//
// Usage: node framing.mjs [baseUrl]   (default http://127.0.0.1:8080; the built app with
//        its data/ folder). Env: E2E_DEVICES=name,name (subset), E2E_VIDEO (default
//        m4sSThxGQL4), E2E_SHARD=i/n, OUT (default out-framing), CHROME_PATH (else
//        Playwright's Chromium).
// Exit code 1 on any problem. A summary table goes to $GITHUB_STEP_SUMMARY.
import { chromium, devices as profiles } from 'playwright';
import { PNG } from 'pngjs';
import fs from 'node:fs';
import { installFakeYoutube } from './fake-youtube.mjs';
import { CARD_HTML, analyzeFrame } from '../../../qa/testcard.mjs';
import { knownEntry, loadKnown } from '../../../qa/known.mjs';

const BASE = (process.argv[2] || 'http://127.0.0.1:8080').replace(/\/$/, '');
const VIDEO = process.env.E2E_VIDEO || 'm4sSThxGQL4';
const OUT = process.env.OUT || 'out-framing';
const MAX_BAND = Number(process.env.MAX_BAND || 4);
const ONLY = (process.env.E2E_DEVICES || '').split(',').filter(Boolean);
// E2E_SHARD=i/n runs every n-th device from the i-th (1-based), for parallel CI jobs.
const [SHARD, SHARDS] = (process.env.E2E_SHARD || '1/1').split('/').map(Number);
const MATRIX = JSON.parse(fs.readFileSync(new URL('../../../qa/devices.json', import.meta.url), 'utf8')).devices
  .filter((d) => !ONLY.length || ONLY.includes(d.name))
  .filter((_, i) => i % SHARDS === SHARD - 1);
fs.mkdirSync(OUT, { recursive: true });

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const within = (p, ms, what) => Promise.race([p, sleep(ms).then(() => { throw new Error(`${what} timed out after ${ms} ms`); })]);
const log = (m) => console.log(`[${new Date().toISOString().slice(11, 19)}] ${m}`);
const rows = [];
const failures = [];
const knownSeen = [];
const KNOWN = loadKnown();

const browser = await chromium.launch({
  executablePath: process.env.CHROME_PATH || undefined,
  // Flutter draws with WebGL; on a GPU-less runner that is SwiftShader.
  args: ['--enable-unsafe-swiftshader', '--ignore-gpu-blocklist', '--use-angle=swiftshader'],
});

/** The browser context for one entry of qa/devices.json. Pixel ratio capped at 2 (speed). */
function contextOptions(d) {
  if (d.profile) {
    const p = profiles[d.profile];
    if (!p) throw new Error(`unknown Playwright profile "${d.profile}"`);
    return { ...p, deviceScaleFactor: Math.min(2, p.deviceScaleFactor || 1) };
  }
  // A bare size: a desktop window, or a phone/tablet size no profile has (touch).
  if (d.kind !== 'desktop') return { viewport: { width: d.width, height: d.height }, deviceScaleFactor: 2, hasTouch: true, isMobile: true };
  return { viewport: { width: d.width, height: d.height }, deviceScaleFactor: 1 };
}

async function runDevice(d) {
  const opts = contextOptions(d);
  const ctx = await browser.newContext(opts);
  await installFakeYoutube(ctx, { embed: CARD_HTML });
  await ctx.addInitScript(() => {
    localStorage.setItem('flutter.onboarded', 'true');
    localStorage.setItem('flutter.native_lang', '"vi"');
    localStorage.setItem('flutter.topics', '["1","2","3"]');
  });
  const page = await ctx.newPage();
  const errors = [];
  page.on('pageerror', (e) => errors.push(e.message.slice(0, 200)));
  const touch = !!opts.hasTouch;
  const tapAt = (x, y) => (touch ? page.touchscreen.tap(x, y) : page.mouse.click(x, y));
  const dpr = opts.deviceScaleFactor;

  // The app's srcdoc page that holds the YouTube player, and the video's box in the page.
  const HOST = `(() => { for (const f of document.querySelectorAll('iframe')) { try { if (f.contentWindow.player) return f; } catch (_) {} } return null; })()`;
  const state = () => within(page.evaluate(`(() => { const f = ${HOST}; try { return f ? f.contentWindow.player.getPlayerState() : null; } catch (e) { return null; } })()`), 5000, 'player state').catch(() => null);
  const box = () => page.evaluate(`(() => { const f = ${HOST}; if (!f) return null; const r = f.getBoundingClientRect(); return { x: r.left, y: r.top, w: r.width, h: r.height }; })()`);

  // Flutter builds its accessibility tree (our handle on its buttons) after a click on
  // its "Enable accessibility" placeholder.
  async function semantics() {
    for (let i = 0; i < 20; i++) {
      if (await page.evaluate(() => document.querySelectorAll('flt-semantics').length > 3)) return;
      // Desktop browsers take a click on the element; Android/iOS user agents want a
      // real tap in its middle (as TalkBack does).
      const c = await page.evaluate(() => {
        const p = document.querySelector('flt-semantics-placeholder');
        if (!p) return null;
        const r = p.getBoundingClientRect();
        return { x: r.x + r.width / 2, y: r.y + r.height / 2 };
      });
      if (c && touch && c.x >= 0 && c.y >= 0) await page.touchscreen.tap(c.x, c.y);
      else await page.evaluate(() => document.querySelector('flt-semantics-placeholder')?.click());
      await sleep(i < 3 ? 700 : 1500);
    }
    throw new Error('could not turn on Flutter semantics');
  }
  const node = (label) => page.evaluate((label) => {
    for (const e of document.querySelectorAll('flt-semantics')) {
      const names = [e.getAttribute('aria-label') || '', [...e.childNodes].filter((n) => n.nodeType === 3).map((n) => n.textContent).join(''), e.innerText || ''];
      if (!names.some((n) => n.trim() === label)) continue;
      const r = e.getBoundingClientRect();
      if (r.width > 2 && r.height > 2 && r.bottom > 0 && r.top < innerHeight) return { x: r.x + r.width / 2, y: r.y + r.height / 2 };
    }
    return null;
  }, label);
  // The overlay buttons (Fullscreen, Exit fullscreen) show after a tap on the video;
  // while they are hidden, a tap there only wakes the controls. Tapped until `then`
  // (the label the next screen shows) is there.
  async function tapOverlay(label, then) {
    await semantics();
    for (let i = 0; i < 6; i++) {
      const n = await node(label);
      if (n) await tapAt(n.x, n.y);
      else { const b = await box(); if (b) await tapAt(b.x + b.w * 0.3, b.y + b.h * 0.6); }
      await sleep(900);
      if (await node(then)) return;
    }
    const seen = await page.evaluate(() => [...new Set([...document.querySelectorAll('flt-semantics')].map((e) => (e.getAttribute('aria-label') || e.innerText || '').trim()).filter(Boolean))].slice(0, 30).join(' | '));
    throw new Error(`"${label}" did not lead to "${then}" (on screen: ${seen})`);
  }
  // Controls and the centre button hide a few seconds after play; the mouse leaves the video.
  async function settle(ms = 7000) {
    if (!touch) await page.mouse.move(1, 1);
    await sleep(ms);
  }
  async function measure(step, { fullscreen = false, ignoreBands = [] } = {}) {
    const png = await page.screenshot();
    const file = `${d.name}-${step}.png`;
    fs.writeFileSync(`${OUT}/${file}`, png);
    const vp = page.viewportSize();
    const a = analyzeFrame(PNG.sync.read(png), { dpr, maxBand: fullscreen ? Infinity : MAX_BAND, ignoreBands });
    const problems = [...a.problems];
    if (a.found && fullscreen) {
      // Fills the screen on one axis, centred on the other.
      const fillsW = a.rect.w >= vp.width - 2, fillsH = a.rect.h >= vp.height - 2;
      if (!fillsW && !fillsH) problems.push(`fullscreen video is ${Math.round(a.rect.w)}x${Math.round(a.rect.h)} in a ${vp.width}x${vp.height} screen (should fill its width or height)`);
      const cx = a.rect.x + a.rect.w / 2 - vp.width / 2, cy = a.rect.y + a.rect.h / 2 - vp.height / 2;
      if (Math.abs(cx) > 2 || Math.abs(cy) > 2) problems.push(`fullscreen video is off centre by ${cx.toFixed(0)},${cy.toFixed(0)} px`);
    }
    const r = a.rect ? `${Math.round(a.rect.w)}x${Math.round(a.rect.h)}@${Math.round(a.rect.x)},${Math.round(a.rect.y)}` : '-';
    const bands = a.bands ? ['top', 'right', 'bottom', 'left'].map((s) => a.bands[s]).join('/') : '-';
    const fresh = [], known = [];
    for (const p of problems) {
      const k = knownEntry(KNOWN, { app: 'app-web', device: d.name, step, problem: p });
      if (k) { known.push(`${p} (KNOWN: ${k.why})`); knownSeen.push(k); } else fresh.push(p);
    }
    rows.push({ device: d.name, viewport: `${vp.width}x${vp.height}`, step, video: r, bands, ok: !fresh.length, problems: [...fresh, ...known], file });
    for (const p of fresh) failures.push(`${d.name} ${step}: ${p} (${file})`);
    log(`${d.name} ${step}: ${fresh.length ? `FAIL ${fresh.join('; ')}` : known.length ? 'known problem only' : 'ok'}${known.length ? ` [${known.join('; ')}]` : ''} video ${r} bands t/r/b/l ${bands}`);
  }

  try {
    await page.goto(`${BASE}/#/watch/${VIDEO}`, { waitUntil: 'domcontentloaded', timeout: 60000 });
    let b = null;
    for (let i = 0; i < 60 && !(b = await box()); i++) await sleep(500);
    if (!b) throw new Error('the player never appeared');
    await sleep(1500);
    // Start like a learner: a tap on the video (the app's own play button sits in its middle).
    for (let i = 0; i < 4 && (await state()) !== 1; i++) {
      b = await box();
      await tapAt(b.x + b.w / 2, b.y + b.h / 2);
      await sleep(1500);
    }
    if ((await state()) !== 1) throw new Error(`a tap on the video did not start it (state ${await state()})`);
    await settle();
    // The app's subtitle area sits under the video, black by design. A phone held
    // sideways shows the video fullscreen (the immersive layout).
    const vp0 = page.viewportSize();
    await measure('watch', { ignoreBands: ['bottom'], fullscreen: d.kind === 'phone' && vp0.width > vp0.height });

    await tapOverlay('Fullscreen', 'Exit fullscreen');
    await settle();
    await measure('fullscreen', { fullscreen: true });
    await tapOverlay('Exit fullscreen', 'Fullscreen');
    await sleep(1500);

    if (d.kind !== 'desktop') {
      const vp = page.viewportSize();
      await page.setViewportSize({ width: vp.height, height: vp.width });
      await settle(4000);
      // A phone turned sideways shows the video fullscreen; a tablet keeps the page.
      await measure('rotate', { fullscreen: d.kind === 'phone' && vp.height > vp.width, ignoreBands: ['bottom'] });
      await page.setViewportSize(vp);
    }
  } catch (e) {
    failures.push(`${d.name}: ${e.message}`);
    log(`${d.name}: ERROR ${e.message}`);
    await page.screenshot({ path: `${OUT}/${d.name}-error.png` }).catch(() => {});
  }
  for (const e of [...new Set(errors)].slice(0, 5)) log(`${d.name}: page error ${e}`);
  await ctx.close();
}

for (const d of MATRIX) await runDevice(d);
await browser.close();

const table = ['| Device | Screen | Step | Video (w x h @ x,y) | Black bands t/r/b/l | Result |', '|---|---|---|---|---|---|',
  ...rows.map((r) => `| ${r.device} | ${r.viewport} | ${r.step} | ${r.video} | ${r.bands} | ${r.ok ? (r.problems.length ? `known: ${r.problems.join('; ')}` : 'ok') : `**FAIL** ${r.problems.join('; ')}`} |`)].join('\n');
fs.writeFileSync(`${OUT}/summary.md`, `${table}\n`);
fs.writeFileSync(`${OUT}/summary.json`, JSON.stringify(rows, null, 1));
if (process.env.GITHUB_STEP_SUMMARY) fs.appendFileSync(process.env.GITHUB_STEP_SUMMARY, `### Video framing (app web build)\n\n${table}\n\n`);
console.log(`\n${table}\n`);
// A known problem that no longer shows on any device it names (in a full run) is stale.
if (!ONLY.length && SHARDS === 1) {
  for (const k of KNOWN.filter((k) => k.app === 'app-web')) {
    if (!knownSeen.includes(k)) console.log(`::warning::qa/known-issues.json entry no longer happens, remove it: ${JSON.stringify(k)}`);
  }
}
if (failures.length) {
  console.log(`${failures.length} framing problem(s):\n- ${failures.join('\n- ')}`);
  process.exit(1);
}
console.log('Framing OK on every device.');
