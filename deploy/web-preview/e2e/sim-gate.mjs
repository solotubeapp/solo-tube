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
import { execFileSync, spawn } from 'node:child_process';

const BASE = process.argv[2] || 'http://127.0.0.1:8080';
const VIDEOS = (process.env.E2E_VIDEOS || 'm4sSThxGQL4,FbSNfj2S6Pw').split(',');
const OUT = 'out';
fs.mkdirSync(OUT, { recursive: true });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const within = (p, ms = 15000, what = 'call') =>
  Promise.race([p, sleep(ms).then(() => { throw new Error(`${what} timed out after ${ms} ms`); })]);
const failures = [];
const UDID = process.env.SIM_UDID || 'booted';
const T0 = Date.now();
const log = (m) => console.log(`[${String(Math.round((Date.now() - T0) / 1000)).padStart(4)}s] ${m}`);
// Screenshots come from the simulator itself (`simctl io screenshot`), not from
// WebDriver: safaridriver's screenshot never answered on the CI runner (run 5),
// and the simulator's picture is exactly what the iPhone user sees.
// The runner is slow while Flutter boots (one simctl call took over 30 s in run 6).
function simPng() {
  const f = `${OUT}/_screen.png`;
  for (let i = 1; ; i++) {
    try { execFileSync('xcrun', ['simctl', 'io', UDID, 'screenshot', f], { timeout: 90000, stdio: 'ignore' }); return fs.readFileSync(f); }
    catch (e) { if (i >= 2) throw e; log(`simctl screenshot failed (${e.message}), retrying`); }
  }
}
// Prints a screenshot into the log (top part of the screen, half size).
function printShot(name, png, bottomPx) {
  try {
    const a = PNG.sync.read(png);
    const h = Math.min(a.height, Math.ceil(bottomPx || a.height));
    const o = new PNG({ width: a.width >> 1, height: h >> 1 });
    for (let y = 0; y < o.height; y++) for (let x = 0; x < o.width; x++) {
      const i = ((y * 2) * a.width + x * 2) * 4, j = (y * o.width + x) * 4;
      o.data[j] = a.data[i]; o.data[j + 1] = a.data[i + 1]; o.data[j + 2] = a.data[i + 2]; o.data[j + 3] = 255;
    }
    console.log(`E2E_SHOT ${name} ${PNG.sync.write(o).toString('base64')}`);
  } catch (e) { log(`could not print ${name}: ${e.message}`); }
}
function simShot(name) {
  try { const png = simPng(); fs.writeFileSync(`${OUT}/${name}.png`, png); printShot(name, png); }
  catch (e) { log(`simctl screenshot failed: ${e.message}`); }
}
// Every WebDriver call goes through this: a hard time limit, and on a hang a
// simulator screenshot so the log shows where and why it hung.
class Hang extends Error {}
let hangs = 0;
async function D(what, fn, ms = 60000) {
  let timer;
  try {
    return await Promise.race([fn(), new Promise((_, rej) => { timer = setTimeout(() => rej(new Hang(`${what}: no answer from Safari in ${ms} ms`)), ms); })]);
  } catch (e) {
    if (e instanceof Hang) { log(`HANG ${e.message}`); simShot(`hang-${++hangs}`); }
    throw e;
  } finally { clearTimeout(timer); }
}
const KEY_SHOTS = /^(before-play|start-1200ms|playing-6000ms|tap-while-playing-800ms|paused-1500ms|seek-paused-1500ms|seek-playing-800ms|ending-3000ms)$/;

// Runs inside the YouTube embed frame: YouTube UI elements it is showing now.
const SHOWN_UI = `
  const vw = innerWidth, vh = innerHeight, out = [];
  const skip = /ytp-(gradient|spinner|tooltip|contextmenu|popup|settings-menu|storyboard|bezel|player-content|chrome-controls|svg-shadow)/;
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
    out.push({ tag: el.tagName.toLowerCase(), cls: cls.slice(0, 90), text: text.slice(0, 40),
      x: Math.max(0, r.left), y: Math.max(0, r.top),
      w: Math.min(vw, r.right) - Math.max(0, r.left), h: Math.min(vh, r.bottom) - Math.max(0, r.top) });
  }
  const adEl = document.querySelector('.ad-showing, .ad-interrupting, [class*="ytp-ad-"], [class*="ytmAd"], [class*="AdBadge"], [class*="ad-badge"]');
  let ad = false;
  if (document.querySelector('.ad-showing, .ad-interrupting')) ad = true;
  else if (adEl) { const r = adEl.getBoundingClientRect(); const cs = getComputedStyle(adEl); ad = r.width > 0 && r.height > 0 && cs.display !== 'none' && cs.visibility !== 'hidden'; }
  const errEl = document.querySelector('[class*="ErrorScreen"], [class*="error-screen"], .ytp-error, [class*="rrorContent"]');
  const err = errEl && errEl.getBoundingClientRect().width > 0 ? (errEl.innerText || '').replace(/\s+/g, ' ').trim().slice(0, 160) : '';
  return { els: out, vw, vh, ad, err, adCls: adEl ? String(adEl.className.baseVal ?? adEl.className).slice(0, 80) : '' };`;

// Top document helpers: the app's srcdoc iframe that hosts the YouTube player.
const HOST = (id) => `
  for (const f of document.querySelectorAll('iframe')) {
    try { if (f.contentDocument && f.contentDocument.getElementById('youtube_${id.replaceAll('-', '_')}')) return f; } catch (_) {}
  }
  return null;`;

// box is in page CSS px; cal maps page px to screen px (see calibrate()).
function diffInBox(a, b, box, cal) {
  const x0 = Math.floor(cal.ox + (box.x + 2) * cal.s), y0 = Math.floor(cal.oy + (box.y + 2) * cal.s);
  const x1 = Math.ceil(cal.ox + (box.x + box.w - 2) * cal.s), y1 = Math.ceil(cal.oy + (box.y + box.h - 2) * cal.s);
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

const R3 = (n) => Math.round(n * 1000) / 1000;
const adsSeen = [];
const summary = [];
// A Hang means the Safari session is stuck: let it through. Other errors -> null.
const soft = (p) => p.catch((e) => { if (e instanceof Hang) throw e; return null; });

async function run(driver, videoId) {
  log(`${videoId}: opening the blank page`);
  // Set the app's storage on a non-app page of the same origin, then load the app
  // fresh (a hash-only navigation would not reload an already running app).
  await D('open e2e-blank.html', () => driver.get(`${BASE}/e2e-blank.html`), 100000); // JSON would open as a download on iPhone
  await D('set localStorage', () => driver.executeScript(`localStorage.clear();
    localStorage.setItem('flutter.onboarded', 'true');
    localStorage.setItem('flutter.native_lang', '"vi"');
    localStorage.setItem('flutter.topics', '["1","2","3"]');`));
  log(`${videoId}: opening the app`);
  await D('open the app', () => driver.get(`${BASE}/?v=${videoId}#/watch/${videoId}`), 100000);
  log(`${videoId}: app loaded, waiting for the YouTube player`);
  let ready = false;
  for (let i = 0; i < 60 && !ready; i++) {
    ready = await soft(D('player ready?', () => driver.executeScript(`const f = (() => {${HOST(videoId)}})(); return !!(f && f.contentWindow.player && f.contentWindow.player.getPlayerState);`), 60000));
    if (!ready) await sleep(1000);
  }
  if (!ready) { failures.push(`${videoId}: YouTube player never became ready`); await save(driver, `${videoId}-noplayer`); return; }
  log(`${videoId}: player ready`);
  await sleep(2500);

  const player = (expr) => soft(D(`player ${expr.slice(0, 40)}`, () => driver.executeScript(`const f = (() => {${HOST(videoId)}})(); if (!f) return null; const player = f.contentWindow.player; try { return ${expr}; } catch (e) { return 'ERR ' + e; }`)));
  const state = () => player('player.getPlayerState()');
  const time = () => player('Math.round(player.getCurrentTime()*10)/10');
  // Page-coordinate box of the YouTube iframe (inside the app's srcdoc iframe).
  const ytBox = () => soft(D('YouTube box', () => driver.executeScript(`const f = (() => {${HOST(videoId)}})(); if (!f) return null;
    const o = f.getBoundingClientRect(); const inner = f.contentDocument.querySelector('iframe');
    const r = inner ? inner.getBoundingClientRect() : { left: 0, top: 0, width: o.width, height: o.height };
    return { x: o.left + r.left, y: o.top + r.top, w: r.width, h: r.height, vw: innerWidth, vh: innerHeight };`)));
  const hideIframe = (h) => D('hide iframe', () => driver.executeScript(`const f = (() => {${HOST(videoId)}})(); if (f) f.style.visibility = ${h ? "'hidden'" : "''"};`));
  const ytUi = async () => {
    const outer = await D('find host iframe', () => driver.executeScript(`return (() => {${HOST(videoId)}})();`));
    if (!outer) return null;
    try {
      await D('enter host iframe', () => driver.switchTo().frame(outer));
      const inner = await D('find YouTube iframe', () => driver.findElement(By.css('iframe')));
      await D('enter YouTube iframe', () => driver.switchTo().frame(inner));
      return await D('list YouTube UI', () => driver.executeScript(SHOWN_UI));
    } finally { await D('leave iframes', () => driver.switchTo().defaultContent()); }
  };
  // A real finger tap (iPhone Safari needs touch input to count as a user gesture).
  const tap = async (fx, fy) => {
    const b = await ytBox();
    if (!b) throw new Error('no YouTube box to tap on');
    const x = Math.max(1, Math.min(b.vw - 2, Math.round(b.x + b.w * fx)));
    const y = Math.max(1, Math.min(b.vh - 2, Math.round(b.y + b.h * fy)));
    const finger = new Pointer('finger', Pointer.Type.TOUCH);
    log(`${videoId}: touch tap at ${x},${y} (${fx},${fy} of the video)`);
    await D('touch tap', () => driver.actions({ async: true })
      .insert(finger, finger.move({ x, y, origin: Origin.VIEWPORT, duration: 0 }), finger.press(), finger.release())
      .perform());
  };

  // Where the page sits on the simulator screen: put a magenta square at page
  // (0,0), 40x40 CSS px, and find it in a simulator screenshot.
  const calibrate = async () => {
    await D('marker on', () => driver.executeScript(`const d = document.createElement('div'); d.id = 'e2e-marker';
      d.style.cssText = 'position:fixed;left:0;top:0;width:40px;height:40px;background:#ff00ff;z-index:2147483647;pointer-events:none';
      document.documentElement.appendChild(d);`));
    await sleep(700);
    const img = PNG.sync.read(simPng());
    await D('marker off', () => driver.executeScript(`const d = document.getElementById('e2e-marker'); if (d) d.remove();`));
    let x0 = 1e9, y0 = 1e9, x1 = -1, y1 = -1;
    for (let y = 0; y < img.height; y++) for (let x = 0; x < img.width; x++) {
      const i = (y * img.width + x) * 4;
      if (img.data[i] > 200 && img.data[i + 1] < 90 && img.data[i + 2] > 200) { if (x < x0) x0 = x; if (y < y0) y0 = y; if (x > x1) x1 = x; if (y > y1) y1 = y; }
    }
    if (x1 < 0) throw new Error('calibration marker not found on the simulator screen');
    return { ox: x0, oy: y0, s: (x1 - x0 + 1) / 40, sy: (y1 - y0 + 1) / 40 };
  };
  const cal = await calibrate();
  const shotBottom = { v: 0 };
  { const b0 = await ytBox(); if (b0) shotBottom.v = cal.oy + (b0.y + b0.h + 120) * cal.s; }
  log(`${videoId}: page (0,0) is at screen px (${cal.ox},${cal.oy}), ${cal.s} px per CSS px (y ${cal.sy})`);
  if (Math.abs(cal.s - cal.sy) > 0.1) throw new Error(`calibration is not square: ${JSON.stringify(cal)}`);

  // Records what a tap does: the touch/pointer events the page receives, and the
  // player calls the app makes (with the page's user-activation state at that time).
  await D('instrument taps', () => driver.executeScript(`const f = (() => {${HOST(videoId)}})(); const w = f.contentWindow;
    window.__e2eEv = []; w.__e2eCalls = [];
    for (const t of ['touchstart', 'touchend', 'pointerdown', 'pointerup', 'click']) window.addEventListener(t, (e) => {
      const p = (e.changedTouches && e.changedTouches[0]) || e;
      window.__e2eEv.push(t + (e.pointerType ? '/' + e.pointerType : '') + '@' + Math.round(p.clientX) + ',' + Math.round(p.clientY) + (e.isTrusted ? '' : ' UNTRUSTED') + ' on ' + ((e.target && e.target.tagName) || '?').toLowerCase());
    }, true);
    const act = (x) => (x.navigator.userActivation ? (x.navigator.userActivation.isActive ? 'active' : 'inactive') : 'n/a');
    for (const m of ['playVideo', 'pauseVideo', 'seekTo', 'loadVideoById', 'cueVideoById', 'mute', 'unMute']) {
      const o = w.player[m]; if (typeof o !== 'function') continue;
      w.player[m] = function () { w.__e2eCalls.push(m + '(' + [...arguments].join(',').slice(0, 30) + ') top ' + act(window) + ', frame ' + act(w)); return o.apply(this, arguments); };
    }
    return true;`));
  const tapReport = async (what) => {
    const r = await soft(D('tap report', () => driver.executeScript(`const f = (() => {${HOST(videoId)}})(); const w = f && f.contentWindow;
      const out = { ev: window.__e2eEv || [], calls: (w && w.__e2eCalls) || [] }; window.__e2eEv = []; if (w) w.__e2eCalls = []; return out;`)));
    log(`${videoId}: ${what}: page got ${r && r.ev.length ? r.ev.join(' | ') : 'NO touch/pointer events'}; app called ${r && r.calls.length ? r.calls.join(' | ') : 'no player method'}`);
    return r;
  };

  let shot = 0;
  async function check(label) {
    const name = `${videoId}-${String(++shot).padStart(2, '0')}-${label}`;
    const t0 = Date.now();
    let ui = null;
    try { ui = await ytUi(); } catch (e) { if (e instanceof Hang) throw e; log(`${name}: frame check failed: ${String(e.message).slice(0, 150)}`); }
    const els = ui ? ui.els : [];
    const fb = await ytBox();
    const aPng = simPng();
    fs.writeFileSync(`${OUT}/${name}.png`, aPng);
    const st = await state(), t = await time();
    if (ui && ui.ad) adsSeen.push(`${name} (${ui.adCls})`);
    const leakSet = new Set();
    if (els.length && fb) {
      await hideIframe(true);
      let bPng;
      try { await sleep(250); bPng = simPng(); } finally { await hideIframe(false); }
      const a = PNG.sync.read(aPng), b = PNG.sync.read(bPng);
      els.forEach((el, i) => {
        const d = diffInBox(a, b, { x: fb.x + el.x, y: fb.y + el.y, w: el.w, h: el.h }, cal);
        if (d.changedFrac > 0.15 && d.mean > 6) leakSet.add(i);
        el.diff = Math.round(d.changedFrac * 100);
      });
    }
    // Rects as a fraction of the YouTube video box: [left, top, width, height].
    const rows = els.map((el, i) => ({ c: el.cls.split(' ')[0] || el.tag, t: el.text, r: ui ? [R3(el.x / ui.vw), R3(el.y / ui.vh), R3(el.w / ui.vw), R3(el.h / ui.vh)] : null, diff: el.diff, leak: leakSet.has(i) }));
    console.log(`E2E_UI ${JSON.stringify({ name, state: st, t, ad: ui ? ui.ad : null, err: ui ? ui.err : null, frame: ui ? [ui.vw, ui.vh] : null, box: fb, els: rows })}`);
    const leaks = rows.filter((r) => r.leak).map((r) => `${r.c || r.t} @${JSON.stringify(r.r)} (${r.diff}%)`);
    log(`${name}: state ${st}, t=${t}, ad=${ui ? ui.ad : '?'}${ui && ui.err ? `, YouTube error: "${ui.err}"` : ''}, ${els.length} YouTube elements shown, ${leaks.length} visible through the mask (${Date.now() - t0} ms)`);
    summary.push({ name, st, t, ad: ui ? ui.ad : null, n: els.length, leaks: leaks.length, frame: !!ui });
    if (leaks.length) {
      failures.push(`${name}: YouTube UI visible: ${[...new Set(leaks)].slice(0, 8).join('; ')}`);
      printShot(`${name}-LEAK`, aPng, shotBottom.v);
    } else if (KEY_SHOTS.test(label)) printShot(name, aPng, shotBottom.v);
    return st;
  }
  const at = async (label, ...delays) => { let t = Date.now(); for (const d of delays) { await sleep(Math.max(0, t + d - Date.now())); await check(`${label}-${d}ms`); } };

  await check('before-play');
  await tap(0.5, 0.5); // the app's play button, a real touch
  await at('start', 1200, 4500);
  let started = false;
  for (let i = 0; i < 10 && !started; i++) {
    const st = await state(), t = Number(await time()) || 0;
    started = st === 1 || t > 0.5;
    if (!started) await sleep(1000);
  }
  const tr = await tapReport('tap on the play button');
  if (tr && !tr.ev.length) log(`${videoId}: WARNING the touch tap never reached the page, so this run cannot tell whether a tap starts playback`);
  log(`${videoId}: TOUCH TAP ON THE APP'S PLAY BUTTON ${started ? 'STARTED' : 'DID NOT START'} PLAYBACK (state ${await state()}, t=${await time()})`);
  if (!started) {
    failures.push(`${videoId}: a touch tap on the app's play button did not start the video (state ${await state()}; tap ${tr && tr.ev.length ? 'reached the page' : 'did NOT reach the page'}; app called ${tr && tr.calls.length ? tr.calls.join(' | ') : 'no player method'})`);
    await save(driver, `${videoId}-tap-did-not-start`);
    await player('(player.playVideo(), 1)');
    await at('start-api', 1500, 5000);
    log(`${videoId}: after playVideo() from the API: state ${await state()}, t=${await time()}`);
  }
  let played = (await state()) === 1;
  await at('playing', 6000);
  await tap(0.2, 0.5); // the iPhone bug: a tap on the playing video
  await at('tap-while-playing', 300, 800, 2500);
  await tapReport('tap on the video');
  await tap(0.8, 0.25);
  await at('tap2-while-playing', 300, 2000);
  await tapReport('second tap on the video');
  await player('(player.pauseVideo(), 1)');
  await at('paused', 1500, 5000);
  await player('(player.seekTo(player.getCurrentTime() + 30, true), 1)');
  await at('seek-paused', 300, 1500);
  await player('(player.playVideo(), 1)');
  await at('resume', 1200, 3000);
  played = played || (await state()) === 1;
  await player('(player.seekTo(player.getCurrentTime() + 20, true), 1)');
  await at('seek-playing', 300, 800, 3000);
  const dur = Number(await player('player.getDuration()')) || 0;
  if (dur > 30) {
    await player(`(player.seekTo(${dur - 4}, true), 1)`);
    await at('ending', 3000, 8000);
  }
  if (!played) failures.push(`${videoId}: the video never played, so playback could not be checked`);
  log(`${videoId}: done`);
}

async function save(driver, name) {
  simShot(name);
}

const caps = { browserName: 'safari', platformName: 'iOS', 'safari:useSimulator': true };
if (process.env.SIM_UDID) caps['safari:deviceUDID'] = process.env.SIM_UDID;
async function startSession() {
  // Session start sometimes times out while the simulator wakes Safari: retry.
  for (let attempt = 1; attempt <= 4; attempt++) {
    log(`starting a Safari session on the iOS Simulator (attempt ${attempt})`);
    try {
      const d = await within(new Builder().usingServer('http://127.0.0.1:4444').withCapabilities(caps).build(), 240000, 'session start');
      await D('set timeouts', () => d.manage().setTimeouts({ pageLoad: 90000, script: 30000 }));
      log('session started');
      return d;
    } catch (e) {
      log(`session start failed: ${String(e.message || e).slice(0, 300)}`);
      simShot(`session-start-failed-${attempt}`);
      await sleep(15000);
    }
  }
  return null;
}
const endSession = (d) => d && within(d.quit(), 30000, 'quit').catch(() => {});
// A stuck safaridriver keeps Safari "paired" with the dead session (run 5), so a
// new session needs a new safaridriver and a fresh Safari.
async function restartSafaridriver() {
  log('restarting safaridriver and Safari');
  try { execFileSync('pkill', ['-f', 'safaridriver -p 4444'], { timeout: 10000, stdio: 'ignore' }); } catch (_) {}
  try { execFileSync('xcrun', ['simctl', 'terminate', UDID, 'com.apple.mobilesafari'], { timeout: 30000, stdio: 'ignore' }); } catch (_) {}
  await sleep(3000);
  const logFd = fs.openSync('/tmp/safaridriver.log', 'a');
  spawn('safaridriver', ['-p', '4444', '--diagnose'], { detached: true, stdio: ['ignore', logFd, logFd] }).unref();
  await sleep(8000);
}

let driver = await startSession();
if (!driver) { console.log('FAILED: could not start Safari on the simulator'); process.exit(1); }
for (const v of VIDEOS) {
  // A stuck Safari session (Hang) gets a fresh session and one more try.
  for (let tries = 1; tries <= 2; tries++) {
    const before = failures.length;
    try { await within(run(driver, v), 14 * 60 * 1000, `${v} run`); break; } catch (e) {
      const hung = e instanceof Hang;
      log(`${v}: ${hung ? 'Safari session stuck' : 'test crashed'}: ${String(e.stack || e).slice(0, 600)}`);
      if (!hung) { failures.push(`${v}: test crashed: ${String(e.message || e).slice(0, 300)}`); await save(driver, `${v}-crash`).catch(() => {}); break; }
      simShot(`${v}-stuck-${tries}`);
      if (tries === 2) { failures.push(`${v}: Safari session stuck twice: ${e.message}`); }
      else failures.length = before; // retry from scratch
      await endSession(driver);
      await restartSafaridriver();
      driver = await startSession();
      if (!driver) { failures.push('could not restart Safari'); break; }
    }
  }
  if (!driver) break;
}
await endSession(driver);

console.log('\nCHECKPOINTS (state: 1 playing, 2 paused, 3 buffering, 5 cued, 0 ended):');
for (const s of summary) console.log(`  ${s.name.padEnd(40)} state ${String(s.st).padEnd(4)} t=${String(s.t).padEnd(7)} ad=${String(s.ad).padEnd(5)} shown=${String(s.n).padEnd(3)} visible=${s.leaks}${s.frame ? '' : '  (no frame check)'}`);
console.log(adsSeen.length ? `ADS SHOWN at: ${adsSeen.join(', ')}` : 'NO AD was shown in any checkpoint.');
if (failures.length) {
  console.log(`\nFAILED (${failures.length}):`);
  for (const f of failures) console.log(' -', f);
  process.exit(1);
}
console.log(`\nPASSED: no YouTube UI visible over the player in ${VIDEOS.length} videos (Mobile Safari, iOS Simulator).`);
process.exit(0);
