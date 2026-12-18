// Deploy gate (Quoc, 2026-12-18): YouTube's own UI (title bar, channel avatar,
// "More videos", YouTube logo, link/share buttons, paid-promotion label, end
// screen, captions) must never be visible over the Solo Tube player.
//
// Runs in real Mobile Safari on an iPhone in the iOS Simulator (Apple's
// safaridriver, `safari:useSimulator`), so it sees exactly what an iPhone user
// sees. It walks through start, playing, tapping the video, pause, seeks while
// paused and playing, resume and the end of the video.
//
// How "visible" is decided: at each checkpoint the YouTube frame lists the UI
// elements YouTube is showing right now. The screen is captured twice, as is and
// with the player iframe hidden; if the two differ inside an element's box, that
// element shows through the app's mask and the gate fails.
//
// Usage: node sim-gate.mjs <baseUrl>   (safaridriver listening on :4444)
import { Builder, By, Origin } from 'selenium-webdriver';
import { Pointer } from 'selenium-webdriver/lib/input.js';
import { PNG } from 'pngjs';
import fs from 'node:fs';

const BASE = process.argv[2] || 'http://127.0.0.1:8080';
const VIDEOS = (process.env.E2E_VIDEOS || 'm4sSThxGQL4,FbSNfj2S6Pw').split(',');
const OUT = 'out';
fs.mkdirSync(OUT, { recursive: true });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const within = (p, ms = 15000, what = 'call') =>
  Promise.race([p, sleep(ms).then(() => { throw new Error(`${what} timed out after ${ms} ms`); })]);
const failures = [];
const KEY_SHOTS = /^(before-play|start-1200ms|playing-6000ms|tap-while-playing-800ms|paused-1500ms|seek-playing-800ms|ending-3000ms)$/;

// Runs inside the YouTube embed frame: YouTube UI elements it is showing now.
const SHOWN_UI = `
  const vw = innerWidth, vh = innerHeight, out = [];
  const skip = /ytp-(gradient|spinner|tooltip|contextmenu|popup|settings-menu|storyboard|bezel|iv-|ad-|player-content|chrome-controls|svg-shadow)/;
  for (const el of document.querySelectorAll('[class*="ytp-"], [class*="ytm"], [class*="ytSpec"], a, button')) {
    const cls = typeof el.className === 'string' ? el.className : (el.className && el.className.baseVal) || '';
    if (skip.test(cls)) continue;
    const r = el.getBoundingClientRect();
    if (r.width < 8 || r.height < 8) continue;
    if (r.width * r.height > 0.5 * vw * vh) continue;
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
  return out;`;

// Top document helpers: the app's srcdoc iframe that hosts the YouTube player.
const HOST = (id) => `
  for (const f of document.querySelectorAll('iframe')) {
    try { if (f.contentDocument && f.contentDocument.getElementById('youtube_${id.replaceAll('-', '_')}')) return f; } catch (_) {}
  }
  return null;`;

function diffInBox(a, b, box, scale) {
  const x0 = Math.floor((box.x + 2) * scale), y0 = Math.floor((box.y + 2) * scale);
  const x1 = Math.ceil((box.x + box.w - 2) * scale), y1 = Math.ceil((box.y + box.h - 2) * scale);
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

async function run(driver, videoId) {
  console.log(`${videoId}: loading`);
  // Set the app's storage on a non-app page of the same origin, then load the app
  // fresh (a hash-only navigation would not reload an already running app).
  await driver.get(`${BASE}/e2e-blank.html`); // JSON would open as a download on iPhone
  await driver.executeScript(`localStorage.clear();
    localStorage.setItem('flutter.onboarded', 'true');
    localStorage.setItem('flutter.native_lang', '"vi"');
    localStorage.setItem('flutter.topics', '["1","2","3"]');`);
  await driver.get(`${BASE}/?v=${videoId}#/watch/${videoId}`);
  let ready = false;
  for (let i = 0; i < 60 && !ready; i++) {
    ready = await driver.executeScript(`const f = (() => {${HOST(videoId)}})(); return !!(f && f.contentWindow.player && f.contentWindow.player.getPlayerState);`).catch(() => false);
    if (!ready) await sleep(1000);
  }
  if (!ready) { failures.push(`${videoId}: YouTube player never became ready`); await save(driver, `${videoId}-noplayer`); return; }
  await sleep(2500);

  const player = (expr) => driver.executeScript(`const f = (() => {${HOST(videoId)}})(); if (!f) return null; const player = f.contentWindow.player; try { return ${expr}; } catch (e) { return 'ERR ' + e; }`);
  const state = () => player('player.getPlayerState()');
  // Page-coordinate box of the YouTube iframe (inside the app's srcdoc iframe).
  const ytBox = () => driver.executeScript(`const f = (() => {${HOST(videoId)}})(); if (!f) return null;
    const o = f.getBoundingClientRect(); const inner = f.contentDocument.querySelector('iframe');
    const r = inner ? inner.getBoundingClientRect() : { left: 0, top: 0, width: o.width, height: o.height };
    return { x: o.left + r.left, y: o.top + r.top, w: r.width, h: r.height, vw: innerWidth };`);
  const hideIframe = (h) => driver.executeScript(`const f = (() => {${HOST(videoId)}})(); if (f) f.style.visibility = ${h ? "'hidden'" : "''"};`);
  const ytUi = async () => {
    const outer = await driver.executeScript(`return (() => {${HOST(videoId)}})();`);
    await driver.switchTo().frame(outer);
    const inner = await driver.findElement(By.css('iframe'));
    await driver.switchTo().frame(inner);
    try { return await driver.executeScript(SHOWN_UI); } finally { await driver.switchTo().defaultContent(); }
  };
  // A real finger tap (iPhone Safari needs touch input to count as a user gesture).
  const tap = async (fx, fy) => {
    const b = await ytBox();
    const vh = await driver.executeScript('return innerHeight;');
    const x = Math.max(1, Math.min(b.vw - 2, Math.round(b.x + b.w * fx)));
    const y = Math.max(1, Math.min(vh - 2, Math.round(b.y + b.h * fy)));
    const finger = new Pointer('finger', Pointer.Type.TOUCH);
    await driver.actions({ async: true })
      .insert(finger, finger.move({ x, y, origin: Origin.VIEWPORT, duration: 0 }), finger.press(), finger.release())
      .perform();
  };

  let shot = 0;
  async function check(label) {
    const name = `${videoId}-${String(++shot).padStart(2, '0')}-${label}`;
    const ui = await within(ytUi(), 15000, 'YouTube frame check').catch((e) => { console.log(`${name}: frame check failed: ${e.message}`); return []; });
    const fb = await ytBox();
    const aB64 = await driver.takeScreenshot();
    fs.writeFileSync(`${OUT}/${name}.png`, Buffer.from(aB64, 'base64'));
    const st = await state();
    console.log(`${name}: state ${st}, t=${await player('Math.round(player.getCurrentTime()*10)/10')}, YouTube UI: ${ui.map((u) => (u.cls.split(' ')[0] || u.text)).slice(0, 8).join(', ') || 'none'}`);
    if (KEY_SHOTS.test(label)) console.log(`E2E_SHOT ${name} ${aB64}`);
    if (!ui.length || !fb) return st;
    await hideIframe(true);
    const bB64 = await driver.takeScreenshot();
    await hideIframe(false);
    const a = PNG.sync.read(Buffer.from(aB64, 'base64')), b = PNG.sync.read(Buffer.from(bB64, 'base64'));
    const scale = a.width / fb.vw;
    const leaks = [];
    for (const el of ui) {
      const d = diffInBox(a, b, { x: fb.x + el.x, y: fb.y + el.y, w: el.w, h: el.h }, scale);
      if (d.changedFrac > 0.15 && d.mean > 6) leaks.push(`${el.cls.split(' ')[0] || el.text} (${Math.round(d.changedFrac * 100)}%)`);
    }
    if (leaks.length) {
      failures.push(`${name}: YouTube UI visible: ${[...new Set(leaks)].slice(0, 6).join('; ')}`);
      if (!KEY_SHOTS.test(label)) console.log(`E2E_SHOT ${name}-LEAK ${aB64}`);
    }
    return st;
  }
  const at = async (label, ...delays) => { let t = 0; for (const d of delays) { await sleep(d - t); t = d; await check(`${label}-${d}ms`); } };

  await check('before-play');
  await tap(0.5, 0.5); // the app's play button
  await at('start', 300, 1200, 2500, 4500);
  if ((await state()) !== 1) {
    console.log(`${videoId}: tapping play did not start playback (state ${await state()})`);
    failures.push(`${videoId}: tapping the play button did not start the video`);
    await player('(player.playVideo(), 1)');
    await at('start-api', 1200, 4500);
  }
  let played = (await state()) === 1;
  await at('playing', 6000, 12000);
  await tap(0.2, 0.5); // the iPhone bug: a tap on the playing video
  await at('tap-while-playing', 200, 800, 2000, 4000);
  await tap(0.8, 0.25);
  await at('tap2-while-playing', 200, 800, 2000);
  await player('(player.pauseVideo(), 1)');
  await at('paused', 300, 1500, 4000, 8000);
  await player('(player.seekTo(player.getCurrentTime() + 30, true), 1)');
  await at('seek-paused', 300, 1500, 3000);
  await player('(player.playVideo(), 1)');
  await at('resume', 300, 1200, 2500, 4500);
  played = played || (await state()) === 1;
  await player('(player.seekTo(player.getCurrentTime() + 20, true), 1)');
  await at('seek-playing', 200, 800, 1800, 3000, 5000);
  const dur = Number(await player('player.getDuration()')) || 0;
  if (dur > 30) {
    await player(`(player.seekTo(${dur - 4}, true), 1)`);
    await at('ending', 1000, 3000, 6000, 9000);
  }
  if (!played) failures.push(`${videoId}: the video never played, so playback could not be checked`);
}

async function save(driver, name) {
  const b = await driver.takeScreenshot().catch(() => null);
  if (b) { fs.writeFileSync(`${OUT}/${name}.png`, Buffer.from(b, 'base64')); console.log(`E2E_SHOT ${name} ${b}`); }
}

const caps = { browserName: 'safari', platformName: 'iOS', 'safari:useSimulator': true };
if (process.env.SIM_UDID) caps['safari:deviceUDID'] = process.env.SIM_UDID;
// Session start sometimes times out while the simulator wakes Safari: retry.
let driver;
for (let attempt = 1; attempt <= 4 && !driver; attempt++) {
  console.log(`starting a Safari session on the iOS Simulator (attempt ${attempt})`);
  try {
    driver = await within(new Builder().usingServer('http://127.0.0.1:4444').withCapabilities(caps).build(), 240000, 'session start');
  } catch (e) {
    console.log(`session start failed: ${String(e.message || e).slice(0, 200)}`);
    await sleep(15000);
  }
}
if (!driver) { console.log('FAILED: could not start Safari on the simulator'); process.exit(1); }
await driver.manage().setTimeouts({ pageLoad: 90000, script: 30000 });
console.log('session started');
try {
  for (const v of VIDEOS) {
    try { await within(run(driver, v), 8 * 60 * 1000, `${v} run`); } catch (e) { failures.push(`${v}: test crashed: ${e.stack || e}`); await save(driver, `${v}-crash`); }
  }
} finally {
  await within(driver.quit(), 30000).catch(() => {});
}
if (failures.length) {
  console.log(`\nFAILED (${failures.length}):`);
  for (const f of failures) console.log(' -', f);
  process.exitCode = 1;
} else {
  console.log(`\nPASSED: no YouTube UI visible over the player in ${VIDEOS.length} videos (Mobile Safari, iOS Simulator).`);
}
