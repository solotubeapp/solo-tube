// Android lane, web app: the Flutter web build in real Google Chrome with Playwright's
// "Pixel 7" profile (Android Chrome user agent, 412x839 viewport, touch), so YouTube
// serves its mobile embed player.
//
// Why Playwright + desktop Chrome rather than Chrome inside the Android emulator:
// Playwright reads the cross-origin YouTube frame directly (the element listing
// below), taps with real touch events (trusted, so they count as a user gesture for
// playback), takes exact screenshots and can rotate the viewport. Chrome inside the
// emulator would add a slow, flaky chromedriver/adb hop without seeing anything
// different: YouTube picks its player by user agent, and the Android profile gets
// the same mobile player.
//
// Flow: onboarding -> Home -> open a video -> play (a tap on the app's play button
// must start playback) -> tap on the video -> pause -> double-tap seek -> resume ->
// next/previous sentence -> loop -> auto-pause -> transcript -> tap a word (translate
// sheet) -> fullscreen (portrait hint; landscape fills the screen) -> Words, Profile.
// At every player checkpoint: the YouTube elements YouTube is showing, a screenshot
// as is and one with the player iframe hidden; any YouTube element that shows
// through the app's mask fails the run (common.mjs).
//
// Usage: node web-chrome.mjs [baseUrl]   (default http://127.0.0.1:8080)
import { chromium, devices } from 'playwright';
import { PNG } from 'pngjs';
import fs from 'node:fs';
import { SHOWN_UI, leakCheck, printShot, log, sleep, within, R3, mkOut } from './common.mjs';

const BASE = process.argv[2] || 'http://127.0.0.1:8080';
const VIDEOS = (process.env.E2E_VIDEOS || 'm4sSThxGQL4,FbSNfj2S6Pw').split(',');
const OUT = mkOut(process.env.OUT || 'out-web');
const failures = [];
const summary = [];
const adsSeen = [];
const botWall = new Set(); // videos YouTube refused to play ("confirm you're not a bot")
const fail = (m) => { failures.push(m); log(`FAIL ${m}`); };

const browser = await chromium.launch({
  channel: process.env.CHROME_PATH ? undefined : 'chrome',
  executablePath: process.env.CHROME_PATH || undefined,
  headless: !process.env.HEADED,
  // Flutter draws with WebGL; on a GPU-less runner that is SwiftShader.
  args: ['--enable-unsafe-swiftshader', '--ignore-gpu-blocklist', '--use-angle=swiftshader'],
});
log(`Chrome ${browser.version()}, device Pixel 7: ${devices['Pixel 7'].userAgent}`);
const ctx = await browser.newContext({ ...devices['Pixel 7'] });
const page = await ctx.newPage();
const seen = new Set();
page.on('pageerror', (e) => { const m = `page error ${e.message}`.slice(0, 300); if (!seen.has(m)) { seen.add(m); log(m); } });
page.on('console', (m) => { if (m.type() !== 'error') return; const t = `console ${m.text()}`.slice(0, 300); if (!seen.has(t)) { seen.add(t); log(t); } });

let shotN = 0;
// Screens are also printed into the job log (E2E_SHOT lines), since artifacts may not
// be reachable from where the log is read.
async function screen(name) {
  const png = await page.screenshot();
  const file = `${String(++shotN).padStart(3, '0')}-${name}`;
  fs.writeFileSync(`${OUT}/${file}.png`, png);
  printShot(`web-${file}`, png, { div: 4 });
  return png;
}

// ---- Flutter semantics: find and tap the app's widgets by their labels ----
async function enableSemantics() {
  for (let i = 0; i < 40; i++) {
    const c = await page.evaluate(() => {
      const p = document.querySelector('flt-semantics-placeholder');
      if (!p) return null;
      const r = p.getBoundingClientRect();
      return { x: r.x + r.width / 2, y: r.y + r.height / 2 };
    });
    if (c) {
      // Flutter turns semantics on for a tap exactly in the middle of its placeholder
      // (that is how TalkBack taps).
      await page.touchscreen.tap(c.x, c.y);
      await sleep(1500);
      if (await page.evaluate(() => document.querySelectorAll('flt-semantics').length > 3)) return;
    }
    await sleep(500);
  }
  throw new Error('could not turn on Flutter semantics');
}
// Visible semantics nodes whose label or text is `name` (string: exact, RegExp: test).
async function findNodes(name) {
  const src = name instanceof RegExp ? { re: name.source, flags: name.flags } : { s: name };
  return page.evaluate((src) => {
    const match = (t) => (src.re ? new RegExp(src.re, src.flags).test(t) : t === src.s);
    const out = [];
    for (const e of document.querySelectorAll('flt-semantics')) {
      const label = (e.getAttribute('aria-label') || '').trim();
      const own = [...e.childNodes].filter((n) => n.nodeType === 3).map((n) => n.textContent).join('').trim();
      const text = (e.innerText || '').trim();
      const cands = [label, label.split('\n')[0].trim(), own, own.split('\n')[0].trim(), text, text.split('\n')[0].trim()];
      if (!cands.some((c) => c && match(c))) continue;
      const r = e.getBoundingClientRect();
      if (r.width < 2 || r.height < 2 || r.bottom < 0 || r.top > innerHeight || r.right < 0 || r.left > innerWidth) continue;
      out.push({ x: r.x, y: r.y, w: r.width, h: r.height, role: e.getAttribute('role') || '', checked: e.getAttribute('aria-checked') || e.getAttribute('aria-pressed') || '', label: label || text.slice(0, 40) });
    }
    out.sort((a, b) => a.w * a.h - b.w * b.h); // the innermost node first
    return out;
  }, src);
}
const labels = () => page.evaluate(() => [...new Set([...document.querySelectorAll('flt-semantics')].map((e) => (e.getAttribute('aria-label') || [...e.childNodes].filter((n) => n.nodeType === 3).map((n) => n.textContent).join('')).trim()).filter(Boolean))].slice(0, 40).join(' | ').slice(0, 600)).catch(() => '?');
async function waitFor(name, ms = 10000) {
  const end = Date.now() + ms;
  for (;;) {
    const n = await findNodes(name);
    if (n.length) return n[0];
    if (Date.now() > end) return null;
    await sleep(300);
  }
}
async function tap(name, { ms = 10000, pick = 0 } = {}) {
  let n = await waitFor(name, ms);
  if (pick) { const all = await findNodes(name); n = all[Math.min(pick, all.length - 1)] || n; }
  if (!n) throw new Error(`"${name}" not on screen (on screen: ${await labels()})`);
  await page.touchscreen.tap(n.x + n.w / 2, n.y + n.h / 2);
  await sleep(700);
  return n;
}

// ---- the YouTube player inside the app ----
const HOST = (id) => `(() => { for (const f of document.querySelectorAll('iframe')) {
  try { if (f.contentDocument && f.contentDocument.getElementById('youtube_${id.replaceAll('-', '_')}')) return f; } catch (_) {} }
  return null; })()`;
const player = (id, expr) => within(page.evaluate(`(() => { const f = ${HOST(id)}; if (!f || !f.contentWindow.player) return null; const player = f.contentWindow.player; try { return ${expr}; } catch (e) { return 'ERR ' + e; } })()`), 8000, 'player call').catch(() => null);
const state = (id) => player(id, 'player.getPlayerState()');
const time = async (id) => Number(await player(id, 'Math.round(player.getCurrentTime()*10)/10'));
const ytBox = (id) => page.evaluate(`(() => { const f = ${HOST(id)}; if (!f) return null;
  const o = f.getBoundingClientRect(); const inner = f.contentDocument.querySelector('iframe');
  const r = inner ? inner.getBoundingClientRect() : { left: 0, top: 0, width: o.width, height: o.height };
  return { x: o.left + r.left, y: o.top + r.top, w: r.width, h: r.height, vw: innerWidth, vh: innerHeight }; })()`);
const hideIframe = (id, h) => page.evaluate(`(() => { const f = ${HOST(id)}; if (f) f.style.visibility = ${h ? "'hidden'" : "''"}; })()`);
const ytFrame = () => page.frames().find((f) => /youtube(-nocookie)?\.com\/embed\//.test(f.url()));

async function waitPlayer(id) {
  for (let i = 0; i < 90; i++) {
    if (await page.evaluate(`(() => { const f = ${HOST(id)}; return !!(f && f.contentWindow.player && f.contentWindow.player.getPlayerState); })()`).catch(() => false)) {
      if (ytFrame()) return true;
    }
    await sleep(1000);
  }
  return false;
}

// One checkpoint: YouTube's shown elements, screenshot as is + with the iframe hidden.
async function check(id, label) {
  const name = `${id}-${label}`;
  const t0 = Date.now();
  const yt = ytFrame();
  let ui = null;
  if (yt) ui = await within(yt.evaluate(`(() => {${SHOWN_UI}})()`), 8000, 'YouTube frame').catch((e) => { log(`${name}: frame check failed: ${e.message}`); return null; });
  const fb = await ytBox(id);
  const els = ui ? ui.els : [];
  const vpw = page.viewportSize().width;
  let leakIdx = new Set(), aPng, bPng;
  if (els.length && fb) {
    let s = 1;
    const r = await leakCheck(els, (el) => ({ x: (fb.x + el.x) * s, y: (fb.y + el.y) * s, w: el.w * s, h: el.h * s }),
      async () => { const png = await page.screenshot(); s = PNG.sync.read(png).width / vpw; return png; },
      () => hideIframe(id, true), () => hideIframe(id, false));
    ({ leaks: leakIdx, aPng, bPng } = r);
  } else {
    aPng = await page.screenshot();
    await hideIframe(id, true);
    try { await sleep(200); bPng = await page.screenshot(); } finally { await hideIframe(id, false); }
  }
  const aFile = `${String(++shotN).padStart(3, '0')}-${name}.png`;
  fs.writeFileSync(`${OUT}/${aFile}`, aPng);
  fs.writeFileSync(`${OUT}/${String(++shotN).padStart(3, '0')}-${name}-hidden.png`, bPng);
  const st = await state(id), t = await time(id);
  if (ui && ui.ad) adsSeen.push(name);
  if (ui && /not a bot|Sign in to confirm|content isn.t available|Video unavailable/i.test(ui.err || '')) botWall.add(id);
  const rows = els.map((el, i) => ({ c: el.cls.split(' ')[0] || el.tag, t: el.text, r: ui ? [R3(el.x / ui.vw), R3(el.y / ui.vh), R3(el.w / ui.vw), R3(el.h / ui.vh)] : null, diff: el.diff, leak: leakIdx.has(i) }));
  const leaks = rows.filter((r) => r.leak).map((r) => `${r.c}${r.t ? ` "${r.t}"` : ''} @${JSON.stringify(r.r)} (${r.diff}% visible)`);
  console.log(`E2E_UI ${JSON.stringify({ name, state: st, t, ad: ui ? ui.ad : null, err: ui ? ui.err : null, box: fb, els: rows })}`);
  log(`${name}: state ${st}, t=${t}, ${ui ? `${els.length} YouTube elements shown` : 'NO YouTube frame check'}${ui && ui.err ? `, YouTube error "${ui.err}"` : ''}${ui && ui.ad ? ', AD showing' : ''}, ${leaks.length} visible through the mask (${Date.now() - t0} ms)`);
  summary.push({ name, st, t, n: els.length, leaks: leaks.length, frame: !!ui, ad: ui ? ui.ad : null });
  if (!ui) fail(`${name}: the YouTube frame could not be inspected`);
  const sc = PNG.sync.read(aPng).width / page.viewportSize().width;
  const crop = { top: fb ? Math.max(0, (fb.y - 40) * sc) : 0, bottom: fb ? (fb.y + fb.h + 160) * sc : 0 };
  if (leaks.length) {
    fail(`${name}: YouTube UI visible over the player: ${leaks.slice(0, 8).join('; ')} (screenshot ${aFile})`);
    printShot(`web-${aFile.replace(/\.png$/, '')}-LEAK`, aPng, { div: 2, ...crop });
    printShot(`web-${aFile.replace(/\.png$/, '')}-LEAK-hidden`, bPng, { div: 2, ...crop });
  } else printShot(`web-${aFile.replace(/\.png$/, '')}`, aPng, { div: 4, ...crop });
  return { st, t, ui, leaks };
}
const at = async (id, label, ...delays) => {
  const t0 = Date.now(); let r;
  for (const d of delays) { await sleep(Math.max(0, t0 + d - Date.now())); r = await check(id, `${label}-${d}ms`); }
  return r;
};

async function tapVideo(id, fx, fy) {
  const b = await ytBox(id);
  if (!b) throw new Error('no video box');
  await page.touchscreen.tap(b.x + b.w * fx, b.y + b.h * fy);
}
async function doubleTapVideo(id, fx) {
  const b = await ytBox(id);
  const x = b.x + b.w * fx, y = b.y + b.h * 0.55;
  await page.touchscreen.tap(x, y);
  await sleep(80);
  await page.touchscreen.tap(x, y);
}
// The app's overlay buttons show after a tap on the video; they hide 4 s after play.
async function tapOverlay(id, label) {
  for (let i = 0; i < 4; i++) {
    const n = (await findNodes(label))[0];
    if (n) { await page.touchscreen.tap(n.x + n.w / 2, n.y + n.h / 2); await sleep(500); return; }
    await tapVideo(id, 0.35, 0.65);
    await sleep(600);
  }
  throw new Error(`the overlay button "${label}" never showed`);
}
async function untilState(id, want, ms) {
  const end = Date.now() + ms;
  while (Date.now() < end) { if ((await state(id)) === want) return true; await sleep(300); }
  return false;
}
// While YouTube refuses playback the app shows its own "YouTube can't play this
// video right now" line instead of subtitles and drops the video controls. A step
// that fails then is marked as a consequence of the bot check, never as passed.
let blockedNow = false;
const CANT_PLAY = /can.t play this video right now/;
async function step(name, fn) {
  log(`== ${name}`);
  const before = failures.length;
  try { await within(fn(), 6 * 60 * 1000, name); } catch (e) { fail(`${name}: ${String(e.message || e).slice(0, 300)}`); await screen(`error-${name.replace(/\W+/g, '_')}`).catch(() => {}); }
  if (blockedNow && failures.length > before && (await findNodes(CANT_PLAY).catch(() => [])).length) {
    for (let i = before; i < failures.length; i++) if (!/BLOCKED/.test(failures[i])) failures[i] = `BLOCKED (follows from YouTube's bot check: the app shows "YouTube can't play this video right now" instead of subtitles and controls): ${failures[i]}`;
  }
}

// Records what a tap does: touch/pointer events on the page, player calls the app makes.
async function instrument(id) {
  await page.evaluate(`(() => { const f = ${HOST(id)}; const w = f.contentWindow;
    window.__e2eEv = []; w.__e2eCalls = [];
    for (const t of ['touchstart', 'touchend', 'pointerdown', 'pointerup']) window.addEventListener(t, (e) => {
      const p = (e.changedTouches && e.changedTouches[0]) || e;
      window.__e2eEv.push(t + '@' + Math.round(p.clientX) + ',' + Math.round(p.clientY) + (e.isTrusted ? '' : ' UNTRUSTED'));
    }, true);
    for (const m of ['playVideo', 'pauseVideo', 'seekTo', 'mute', 'unMute']) {
      const o = w.player[m]; if (typeof o !== 'function') continue;
      w.player[m] = function () { w.__e2eCalls.push(m + '(' + [...arguments].join(',').slice(0, 30) + ')'); return o.apply(this, arguments); };
    }
  })()`);
}
const tapReport = () => page.evaluate(`(() => { const f = ${HOST(VIDEOS[0])}; const out = { ev: window.__e2eEv || [], calls: [] };
  for (const g of document.querySelectorAll('iframe')) { try { if (g.contentWindow.__e2eCalls) { out.calls.push(...g.contentWindow.__e2eCalls); g.contentWindow.__e2eCalls = []; } } catch (_) {} }
  window.__e2eEv = []; return out; })()`).catch(() => null);

// ---------------------------------------------------------------- the run
await step('onboarding', async () => {
  await page.goto(`${BASE}/`, { waitUntil: 'domcontentloaded', timeout: 90000 });
  await page.evaluate(() => localStorage.clear());
  await page.goto(`${BASE}/`, { waitUntil: 'domcontentloaded', timeout: 90000 });
  await sleep(4000);
  await enableSemantics();
  // The first run opens the native language picker; Welcome and the steps after it
  // are in the language picked (Vietnamese).
  await waitFor(/Vietnamese/, 30000);
  await screen('01-language');
  await tap(/Vietnamese/);
  await tap('Tiếp tục');
  await waitFor('Bắt đầu', 15000);
  await screen('02-welcome');
  await tap('Bắt đầu');
  await tap(/^Cấp độ 7/);
  await screen('03-level');
  await tap('Tiếp tục');
  for (const topic of ['Kinh doanh & Khởi nghiệp', 'Công nghệ & AI', 'Khoa học dễ hiểu', 'Lịch sử']) await tap(topic);
  await screen('04-topics');
  await tap('Tiếp tục');
  if (!(await waitFor(/^(For You|Following|Trending)$/, 20000))) throw new Error('Home did not open after onboarding');
  await sleep(4000);
  await screen('05-home');
});

let firstId = null;
await step('open a video from Home', async () => {
  // The first video card: the app navigates to #/watch/<id>.
  const cards = await findNodes(/\d+:\d\d/); // cards show the duration
  const card = cards.filter((c) => c.w > 150 && c.y > 80).sort((a, b) => a.y - b.y)[0];
  if (!card) throw new Error('no video card on Home');
  await page.touchscreen.tap(card.x + card.w / 2, card.y + Math.min(card.h / 2, 80));
  for (let i = 0; i < 20 && !/#\/watch\//.test(page.url()); i++) await sleep(500);
  const m = page.url().match(/#\/watch\/([\w-]+)/);
  if (!m) throw new Error(`tapping a card did not open a video (url ${page.url()})`);
  firstId = m[1];
  log(`opened ${firstId} from Home`);
  if (!(await waitPlayer(firstId))) throw new Error(`YouTube player for ${firstId} never loaded`);
  await sleep(2500);
  await check(firstId, '00-home-open-before-play');
  await tapVideo(firstId, 0.5, 0.5);
  const started = await untilState(firstId, 1, 12000);
  await check(firstId, '00-home-open-after-tap');
  if (!started) {
    const wall = botWall.has(firstId);
    fail(`${wall ? 'BLOCKED: ' : ''}${firstId} (opened from Home): a tap on the app's play button did not start playback (state ${await state(firstId)})${wall ? ': YouTube refused playback on this runner ("Sign in to confirm you\'re not a bot")' : ''}`);
  }
  await tap('Back');
  await sleep(2000);
});

for (const id of VIDEOS) {
  let ok = false;
  await step(`${id}: open`, async () => {
    await page.goto(`${BASE}/?v=${id}#/watch/${id}`, { waitUntil: 'domcontentloaded', timeout: 90000 });
    await sleep(3000);
    await enableSemantics();
    if (!(await waitPlayer(id))) throw new Error('YouTube player never became ready');
    await sleep(2500);
    await instrument(id);
    await check(id, '01-before-play');
    ok = true;
  });
  if (!ok) continue;

  await step(`${id}: play`, async () => {
    await tapVideo(id, 0.5, 0.5); // the app's play button sits in the middle of the video
    await at(id, '02-start', 300, 1200, 3000);
    const started = await untilState(id, 1, 10000);
    const tr = await tapReport();
    log(`${id}: tap on Play: page got ${tr && tr.ev.length ? tr.ev.join(' | ') : 'NO touch events'}; app called ${tr && tr.calls.length ? tr.calls.join(' | ') : 'no player method'}`);
    if (!started && !botWall.has(id)) {
      fail(`${id}: a tap on the app's play button did not start playback (state ${await state(id)}, t=${await time(id)}; app called ${tr && tr.calls.length ? tr.calls.join(' | ') : 'no player method'})`);
      await player(id, '(player.mute(), player.playVideo(), 1)');
      await untilState(id, 1, 10000);
    }
    await at(id, '03-playing', 1000, 6000);
  });
  // YouTube's bot check: nothing plays, so the playback steps cannot be tested here.
  // The screens and the YouTube-UI check in the states YouTube does reach still run.
  const blocked = botWall.has(id);
  blockedNow = blocked;
  if (blocked) fail(`${id}: BLOCKED: YouTube refused playback on this runner ("Sign in to confirm you're not a bot"); play, pause, seek, next/previous sentence, loop and auto-pause could not be tested`);
  if (!blocked) {
  await step(`${id}: tap on the video`, async () => {
    await tapVideo(id, 0.2, 0.5);
    await at(id, '04-tap-video', 300, 800, 2500);
    await tapVideo(id, 0.8, 0.25);
    await at(id, '05-tap2-video', 300, 2000);
  });
  await step(`${id}: pause`, async () => {
    await tapOverlay(id, 'Pause');
    if (!(await untilState(id, 2, 5000))) fail(`${id}: the app's Pause button did not pause (state ${await state(id)})`);
    await at(id, '06-paused', 500, 1500, 5000);
  });
  await step(`${id}: double-tap seek while paused`, async () => {
    const before = await time(id);
    await doubleTapVideo(id, 0.8);
    await sleep(1200);
    const after = await time(id);
    log(`${id}: double tap right while paused: t ${before} -> ${after}`);
    if (!(after >= before + 3)) fail(`${id}: double tap on the right did not seek forward 5 s (t ${before} -> ${after})`);
    await at(id, '07-seek-paused', 300, 1500);
  });
  await step(`${id}: resume`, async () => {
    await tapOverlay(id, 'Play');
    if (!(await untilState(id, 1, 8000))) fail(`${id}: the app's Play button did not resume (state ${await state(id)})`);
    await at(id, '08-resume', 300, 1200, 3000);
  });
  await step(`${id}: double-tap seek while playing`, async () => {
    const before = await time(id);
    await doubleTapVideo(id, 0.8);
    await sleep(600);
    const after = await time(id);
    log(`${id}: double tap right while playing: t ${before} -> ${after}`);
    if (!(after >= before + 3.5)) fail(`${id}: double tap on the right while playing did not seek forward (t ${before} -> ${after})`);
    await at(id, '09-seek-playing', 300, 800, 3000);
    const b2 = await time(id);
    await doubleTapVideo(id, 0.2);
    await sleep(600);
    const a2 = await time(id);
    log(`${id}: double tap left: t ${b2} -> ${a2}`);
    if (!(a2 <= b2 - 3)) fail(`${id}: double tap on the left did not seek back (t ${b2} -> ${a2})`);
    await at(id, '10-seek-back', 300, 1500);
  });
  await step(`${id}: next and previous sentence`, async () => {
    let before = await time(id);
    await tap('Next sentence');
    await sleep(500);
    let after = await time(id);
    log(`${id}: next sentence: t ${before} -> ${after}`);
    if (!(after > before + 0.3)) fail(`${id}: Next sentence did not move forward (t ${before} -> ${after})`);
    await at(id, '11-next-sentence', 300, 1500);
    await sleep(1500); // more than 1.5 s into the sentence: Previous restarts it, a second tap goes back
    before = await time(id);
    await tap('Previous sentence');
    await sleep(250);
    await tap('Previous sentence');
    await sleep(500);
    after = await time(id);
    log(`${id}: previous sentence x2: t ${before} -> ${after}`);
    if (!(after < before - 0.5)) fail(`${id}: Previous sentence did not move back (t ${before} -> ${after})`);
    await at(id, '12-previous-sentence', 300, 1500);
  });
  await step(`${id}: loop`, async () => {
    if ((await state(id)) !== 1) await tapOverlay(id, 'Play');
    const n = await tap('Loop this sentence');
    const n2 = (await findNodes('Loop this sentence'))[0];
    log(`${id}: loop toggle ${n.checked || '?'} -> ${n2 && n2.checked}`);
    const ts = [];
    let jumpedBack = false;
    for (let i = 0; i < 40 && !jumpedBack; i++) {
      await sleep(500);
      const t = await time(id);
      if (ts.length && t < ts[ts.length - 1] - 0.4) jumpedBack = true;
      ts.push(t);
    }
    log(`${id}: loop: times ${ts.join(' ')}`);
    if (!jumpedBack) fail(`${id}: Loop this sentence did not replay the sentence within 20 s (t ${ts[0]} -> ${ts[ts.length - 1]})`);
    await at(id, '13-loop', 300, 1500);
    await tap('Loop this sentence');
  });
  await step(`${id}: auto-pause`, async () => {
    if ((await state(id)) !== 1) await tapOverlay(id, 'Play');
    await tap('Auto-pause after each sentence');
    const paused = await untilState(id, 2, 25000);
    log(`${id}: auto-pause: ${paused ? 'paused at the end of the sentence' : 'did NOT pause'} (t=${await time(id)})`);
    if (!paused) fail(`${id}: auto-pause did not pause at the end of a sentence within 25 s`);
    await at(id, '14-auto-paused', 300, 2000);
    await tap('Auto-pause after each sentence');
    await tapOverlay(id, 'Play');
    await untilState(id, 1, 8000);
  });
  } // !blocked
  await step(`${id}: transcript`, async () => {
    await tap('Transcript');
    if (!(await waitFor('Tap a line to jump', 5000))) fail(`${id}: the transcript did not open`);
    await sleep(1000);
    await screen(`${id}-15-transcript`);
    await tap('Hide');
  });
  await step(`${id}: tap a word`, async () => {
    if (!blocked && (await state(id)) !== 1) await tapOverlay(id, 'Play');
    await sleep(1500);
    const b = await ytBox(id);
    let opened = false;
    for (const dx of [-0.2, 0.1, -0.05, 0.25, -0.3, 0.0, 0.15]) {
      await page.touchscreen.tap(b.x + b.w / 2 + b.w * dx, b.y + b.h + 22);
      await sleep(1500);
      if (await waitFor('Save word', 500)) { opened = true; break; }
    }
    await screen(`${id}-16-word-sheet`);
    if (!opened) { fail(`${id}: tapping words in the subtitle line never opened the translate sheet${blocked ? ' (playback was blocked by YouTube, so the line may not have shown)' : ''}`); return; }
    const st = await state(id);
    log(`${id}: translate sheet open, player state ${st}`);
    if (st === 1) fail(`${id}: the video kept playing under the translate sheet`);
    await check(id, '17-word-sheet');
    await tap('Save word');
    await screen(`${id}-18-word-saved`);
    await page.touchscreen.tap(200, 60); // close the sheet
    await sleep(1500);
  });
  await step(`${id}: fullscreen`, async () => {
    if (!blocked) {
      if ((await state(id)) !== 1) await tapOverlay(id, 'Play');
      await untilState(id, 1, 5000);
    }
    await tapOverlay(id, 'Fullscreen');
    await sleep(1500);
    const hint = await waitFor('Turn your device sideways for a bigger picture', 4000);
    if (!hint) fail(`${id}: portrait fullscreen shows no "turn your phone sideways" hint`);
    await at(id, '19-fullscreen-portrait', 300, 3000, 6000);
    const vp = page.viewportSize();
    await page.setViewportSize({ width: vp.height, height: vp.width });
    await sleep(2500);
    const b = await ytBox(id);
    log(`${id}: landscape ${vp.height}x${vp.width}: video at ${JSON.stringify(b)}`);
    if (!b || b.h < vp.width * 0.95 || Math.abs(b.x + b.w / 2 - vp.height / 2) > 8) fail(`${id}: landscape fullscreen does not fill the screen (video ${b ? `${Math.round(b.w)}x${Math.round(b.h)} at ${Math.round(b.x)},${Math.round(b.y)}` : 'missing'} in ${vp.height}x${vp.width})`);
    await at(id, '20-fullscreen-landscape', 300, 3000, 6000);
    await tapVideo(id, 0.3, 0.5);
    await at(id, '21-fullscreen-landscape-tap', 300, 1500);
    await page.setViewportSize(vp);
    await sleep(1500);
    await tapOverlay(id, 'Exit fullscreen');
    await sleep(1500);
    await check(id, '22-after-fullscreen');
  });
  blockedNow = false;
  if (!blocked) await step(`${id}: ending`, async () => {
    const dur = Number(await player(id, 'player.getDuration()')) || 0;
    if (dur > 30) { await player(id, `(player.seekTo(${dur - 4}, true), 1)`); await at(id, '23-ending', 3000, 8000); }
  });
}

await step('Words and Profile tabs', async () => {
  await page.goto(`${BASE}/#/home`, { waitUntil: 'domcontentloaded', timeout: 90000 });
  await sleep(3000);
  await enableSemantics();
  await waitFor(/^(For You|Following|Trending)$/, 20000);
  const words = (await findNodes('Words')).sort((a, b) => b.y - a.y)[0];
  if (!words) throw new Error('no Words tab');
  await page.touchscreen.tap(words.x + words.w / 2, words.y + words.h / 2);
  await sleep(2000);
  await screen('90-words');
  if (!(await findNodes(/./)).length) fail('Words tab is empty');
  const prof = (await findNodes('Profile')).sort((a, b) => b.y - a.y)[0];
  if (!prof) throw new Error('no Profile tab');
  await page.touchscreen.tap(prof.x + prof.w / 2, prof.y + prof.h / 2);
  await sleep(2000);
  await screen('91-profile');
});

await within(browser.close(), 20000).catch(() => {});
console.log('\nCHECKPOINTS (state: -1 unstarted, 0 ended, 1 playing, 2 paused, 3 buffering, 5 cued):');
for (const s of summary) console.log(`  ${s.name.padEnd(44)} state ${String(s.st).padEnd(4)} t=${String(s.t).padEnd(7)} ad=${String(s.ad).padEnd(5)} shown=${String(s.n).padEnd(3)} visible=${s.leaks}${s.frame ? '' : '  (no frame check)'}`);
if (botWall.size) console.log(`YOUTUBE BOT CHECK: YouTube refused playback for ${[...botWall].join(', ')} on this runner; not an app bug, but the player flow was not tested.`);
console.log(adsSeen.length ? `ADS SHOWN at: ${adsSeen.join(', ')}` : 'NO AD was shown in any checkpoint.');
if (failures.length) {
  const real = failures.filter((f) => !f.startsWith('BLOCKED') && !f.includes(': BLOCKED:'));
  console.log(`\nFAILED (${failures.length}):`);
  for (const f of failures) console.log(' -', f);
  console.log(real.length ? `\nVERDICT: FAILED, ${real.length} failure(s) besides YouTube's bot check` : `\nVERDICT: SKIPPED PLAYBACK: everything that could run passed; YouTube refused playback on this runner, so playback was not verified here`);
  // Owner's call (2026-12-19): YouTube's bot check on CI runners is skipped, not a
  // failure. Playback is then checked by hand on a home connection before release.
  if (real.length) process.exitCode = 1;
} else {
  console.log(`\nPASSED: ${summary.length} player checkpoints in Chrome (Pixel 7 profile), no YouTube UI visible over the player; every flow worked.`);
}
