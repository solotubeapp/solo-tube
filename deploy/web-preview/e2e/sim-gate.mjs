// Deploy gate (Quoc, 2026-12-18): YouTube's own UI (title bar, channel avatar,
// "More videos", YouTube logo, link/share buttons, paid-promotion label, end
// screen, captions) must never be visible over the Solo Tube player, and a tap on
// the app's play button must start the video.
//
// Runs in real Mobile Safari on an iPhone in the iOS Simulator, so it sees exactly
// what an iPhone user sees. One video per run (the workflow runs videos in
// parallel). It walks through start, playing, tapping the video, pause, seeks
// while paused and playing, resume and the end of the video.
//
// No safaridriver (it hung on the CI runner again and again). Instead:
//   - the page is opened with `simctl openurl`,
//   - JavaScript runs through the simulator's Web Inspector service (rwi.mjs), in
//     the app page and inside the YouTube iframe,
//   - taps are real touches from AXe (`axe tap`, HID events into the simulator),
//     so Safari treats them as user gestures exactly like a finger,
//   - screenshots are the simulator's own (`simctl io screenshot`).
// Every one of those has a short time limit; nothing can wait forever.
//
// How "visible" is decided: at each checkpoint the YouTube frame lists the UI
// elements YouTube is showing right now. The screen is captured twice, as is and
// with the player iframe hidden; if the two differ inside an element's box, that
// element shows through the app's mask and the gate fails. If the YouTube frame
// cannot be inspected at a checkpoint, that checkpoint fails too (no silent pass).
//
// Usage: SIM_UDID=<udid> node sim-gate.mjs <baseUrl> <videoId>
import { PNG } from 'pngjs';
import fs from 'node:fs';
import { execFile } from 'node:child_process';
import { Inspector, TimeoutError, findSocket } from './rwi.mjs';

const BASE = (process.argv[2] || 'http://127.0.0.1:8080').replace(/\/$/, '');
const VIDEO = process.argv[3] || process.env.E2E_VIDEO || 'm4sSThxGQL4';
const DEVICE = process.env.E2E_DEVICE || 'iphone';        // label only: the workflow boots it
const ORIENT = process.env.E2E_ORIENTATION || 'portrait'; // the workflow turns the simulator first
const UDID = process.env.SIM_UDID;
if (!UDID) { console.log('FAILED: SIM_UDID is not set'); process.exit(1); }
const OUT = 'out';
fs.mkdirSync(OUT, { recursive: true });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const T0 = Date.now();
const log = (m) => console.log(`[${String(Math.round((Date.now() - T0) / 1000)).padStart(4)}s] ${VIDEO}: ${m}`);
const failures = [];
const fail = (m) => { failures.push(m); log(`FAIL ${m}`); };

// A command with a hard time limit (kills it when the limit passes).
function run(cmd, args, ms) {
  return new Promise((resolve, reject) => {
    execFile(cmd, args, { timeout: ms, killSignal: 'SIGKILL', maxBuffer: 64 << 20, encoding: 'buffer' }, (err, stdout, stderr) => {
      if (err) reject(new Error(`${cmd} ${args.slice(0, 3).join(' ')}: ${err.killed ? `killed after ${ms} ms` : `exit ${err.code}`}; ${(String(stderr || '') + ' ' + String(stdout || '')).replace(/\s+/g, ' ').trim().slice(0, 400)}`));
      else resolve(stdout);
    });
  });
}
async function simPng() {
  const f = `${OUT}/_screen.png`;
  for (let i = 1; ; i++) {
    try { await run('xcrun', ['simctl', 'io', UDID, 'screenshot', '--type=png', f], 45000); return fs.readFileSync(f); }
    catch (e) { if (i >= 2) throw e; log(`screenshot failed (${e.message}), retrying`); }
  }
}
// simctl captures the screen in the device's native (portrait) orientation; in
// landscape the picture is turned. ROT (degrees clockwise, found by calibrate())
// turns every capture upright, so capture pixels line up with what the user sees.
let ROT = 0;
function rotate(img, deg) {
  if (!deg) return img;
  const { width: w, height: h, data } = img;
  const o = new PNG({ width: h, height: w });
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
    // clockwise 90: (x,y) -> (h-1-y, x); 270: (x,y) -> (y, w-1-x)
    const nx = deg === 90 ? h - 1 - y : y, ny = deg === 90 ? x : w - 1 - x;
    data.copy(o.data, (ny * h + nx) * 4, (y * w + x) * 4, (y * w + x) * 4 + 4);
  }
  return o;
}
const upright = (png) => rotate(PNG.sync.read(png), ROT);
// Prints a screenshot into the log (top part of the screen, half size): the
// Actions artifact host is not reachable from where results are read, logs are.
function printShot(name, png, bottomPx) {
  try {
    const a = Buffer.isBuffer(png) ? upright(png) : png;
    const h = Math.min(a.height, Math.ceil(bottomPx || a.height));
    const o = new PNG({ width: a.width >> 1, height: h >> 1 });
    for (let y = 0; y < o.height; y++) for (let x = 0; x < o.width; x++) {
      const i = ((y * 2) * a.width + x * 2) * 4, j = (y * o.width + x) * 4;
      o.data[j] = a.data[i]; o.data[j + 1] = a.data[i + 1]; o.data[j + 2] = a.data[i + 2]; o.data[j + 3] = 255;
    }
    console.log(`E2E_SHOT ${name} ${PNG.sync.write(o).toString('base64')}`);
  } catch (e) { log(`could not print ${name}: ${e.message}`); }
}
async function simShot(name, bottomPx) {
  try { const png = await simPng(); fs.writeFileSync(`${OUT}/${name}.png`, png); printShot(name, png, bottomPx); }
  catch (e) { log(`screenshot ${name} failed: ${e.message}`); }
}

// Turns the simulator to landscape (AXe, like Simulator's Rotate menu) and waits
// until Safari's page is wider than tall.
async function toLandscape() {
  if (await soft(js('return innerWidth > innerHeight'))) { log('already landscape'); return; }
  for (let i = 1; i <= 3; i++) {
    try { await run('axe', ['rotate', 'left', '--udid', UDID], 40000); } catch (e) { log(`rotate attempt ${i}: ${e.message.slice(0, 200)}`); }
    for (let k = 0; k < 15; k++) {
      const wide = await soft(js('return innerWidth > innerHeight'));
      if (wide) { log('landscape'); await sleep(2000); return; }
      await sleep(1000);
    }
  }
  throw new Error('the simulator did not turn to landscape');
}

// ---- Web Inspector connection, reopened when it stops answering. ----
let insp = null;
let ytCtx = null;
async function connect() {
  if (insp) insp.close();
  ytCtx = null;
  let sock = null;
  // The socket appears once the simulator's webinspectord is up (slow runners).
  for (let i = 0; !sock; i++) {
    try { sock = await findSocket(); } catch (e) { if (i >= 12) throw e; log(`${e.message.slice(0, 120)}; waiting`); await sleep(5000); }
  }
  insp = new Inspector(sock, log);
  await insp.connect();
  const page = await insp.attach(`${BASE}/?v=${VIDEO}`, 90000);
  log(`inspector attached to ${page.url}`);
}
let stuck = 0;
// Runs JavaScript in the app page (or, with yt, inside the YouTube frame).
async function js(expr, { yt = false, ms = 15000 } = {}) {
  for (let attempt = 1; ; attempt++) {
    try {
      let opts = { ms };
      if (yt) {
        if (!ytCtx) ytCtx = await insp.youtubeContext(8000, VIDEO);
        if (!ytCtx) throw new Error('YouTube frame not found by the inspector');
        opts = { ms, targetId: ytCtx.targetId, contextId: ytCtx.contextId };
      }
      const v = await insp.evaluate(expr, opts);
      stuck = 0;
      return v;
    } catch (e) {
      if (yt) ytCtx = null; // the frame may have been replaced: look it up again
      const stale = yt && /Missing injected script|Cannot find context|frame not found/i.test(e.message);
      if (stale && attempt < 2) { log(`YouTube frame context changed (${e.message.slice(0, 80)}): looking it up again`); continue; }
      const dead = e instanceof TimeoutError || /connection|no page target/.test(e.message);
      if (attempt >= 2 || !dead) throw e;
      if (++stuck >= 2) { log(`inspector stuck (${e.message}): reconnecting`); await connect(); stuck = 0; }
      else log(`inspector slow (${e.message}): retrying`);
    }
  }
}
const soft = (p) => p.catch((e) => { log(`(${String(e.message).slice(0, 160)})`); return null; });

// Top document helper: the app's srcdoc iframe that hosts the YouTube player.
const HOST = `(() => { for (const f of document.querySelectorAll('iframe')) {
  try { if (f.contentDocument && f.contentDocument.getElementById('youtube_${VIDEO.replaceAll('-', '_')}')) return f; } catch (_) {} }
  return null; })()`;
const player = (expr) => soft(js(`const f = ${HOST}; if (!f || !f.contentWindow.player) return null; const player = f.contentWindow.player; try { return ${expr}; } catch (e) { return 'ERR ' + e; }`));
const state = () => player('player.getPlayerState()');
const time = () => player('Math.round(player.getCurrentTime()*10)/10');
// Page-coordinate box of the YouTube iframe (inside the app's srcdoc iframe).
const ytBox = () => soft(js(`const f = ${HOST}; if (!f) return null;
  const o = f.getBoundingClientRect(); const inner = f.contentDocument.querySelector('iframe');
  const r = inner ? inner.getBoundingClientRect() : { left: 0, top: 0, width: o.width, height: o.height };
  // The visible video: the player page clips the (taller) YouTube iframe to its
  // .embed-container (YouTube's UI lies outside it). Taps aim inside it (c*).
  const el = f.contentDocument.querySelector('.embed-container');
  const c = el ? el.getBoundingClientRect() : r;
  return { x: o.left + r.left, y: o.top + r.top, w: r.width, h: r.height, vw: innerWidth, vh: innerHeight,
    cx: o.left + c.left, cy: o.top + c.top, cw: c.width, ch: c.height,
    vis: inner ? getComputedStyle(inner).visibility : getComputedStyle(f).visibility };`));
// Hides or shows the YouTube iframe itself (not the app's own layers) and
// returns the visibility it now has.
// window.__e2ePainted turns true two animation frames later: the change is on
// screen by then (polled before the capture).
const setYtVisible = (show) => js(`const f = ${HOST}; const i = f && f.contentDocument.querySelector('iframe'); if (!i) return null;
  i.style.visibility = ${show ? "''" : "'hidden'"}; window.__e2ePainted = false;
  requestAnimationFrame(() => requestAnimationFrame(() => { window.__e2ePainted = true; }));
  return getComputedStyle(i).visibility;`);
async function painted() {
  for (let k = 0; k < 20; k++) { if (await soft(js('return window.__e2ePainted === true'))) return true; await sleep(150); }
  return false;
}

// Runs inside the YouTube embed frame: YouTube UI elements it is showing now.
const SHOWN_UI = `
  const vw = innerWidth, vh = innerHeight, out = [];
  const skip = /ytp-(gradient|spinner|tooltip|contextmenu|popup|settings-menu|storyboard|player-content|chrome-controls|svg-shadow)/;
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
  const err = errEl && errEl.getBoundingClientRect().width > 0 ? (errEl.innerText || '').replace(/\\s+/g, ' ').trim().slice(0, 160) : '';
  return { els: out, vw, vh, ad, err, adCls: adEl ? String(adEl.className.baseVal ?? adEl.className).slice(0, 80) : '' };`;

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
  return n ? { mean: sum / n, changedFrac: changed / n, changed } : { mean: 0, changedFrac: 0, changed: 0 };
}

// Where the page sits on the (upright) simulator screen: a magenta square at
// page (0,0), 40x40 CSS px, found in a simulator capture. Also finds ROT: the
// turn that makes the capture upright (portrait captures of a landscape screen).
// dev = screen px per iOS point (AXe taps take points).
function findMarker(img) {
  let x0 = 1e9, y0 = 1e9, x1 = -1, y1 = -1;
  for (let y = 0; y < img.height; y++) for (let x = 0; x < img.width; x++) {
    const i = (y * img.width + x) * 4;
    if (img.data[i] > 200 && img.data[i + 1] < 90 && img.data[i + 2] > 200) { if (x < x0) x0 = x; if (y < y0) y0 = y; if (x > x1) x1 = x; if (y > y1) y1 = y; }
  }
  return x1 < 0 ? null : { x0, y0, x1, y1 };
}
async function calibrate() {
  await js(`const d = document.createElement('div'); d.id = 'e2e-marker';
    d.style.cssText = 'position:fixed;left:0;top:0;width:40px;height:40px;background:#ff00ff;z-index:2147483647;pointer-events:none';
    document.documentElement.appendChild(d); return 1;`);
  await sleep(700);
  const png = await simPng();
  const page = await js('return { w: innerWidth, h: innerHeight, dpr: devicePixelRatio }');
  await js(`const d = document.getElementById('e2e-marker'); if (d) d.remove(); return 1;`);
  const raw = PNG.sync.read(png);
  const turns = (raw.width > raw.height) === (page.w > page.h) ? [0] : [90, 270];
  let m = null;
  for (const deg of turns) {
    const img = rotate(raw, deg);
    const f = findMarker(img);
    // The page's (0,0) is near the top-left of the upright screen.
    if (f && f.x0 < img.width / 2 && f.y0 < img.height / 2) { ROT = deg; m = { ...f, uw: img.width, uh: img.height }; break; }
  }
  if (!m) { printShot('calibration-no-marker', raw); throw new Error('calibration marker not found on the simulator screen'); }
  const cal = { ox: m.x0, oy: m.y0, s: (m.x1 - m.x0 + 1) / 40, sy: (m.y1 - m.y0 + 1) / 40, dev: page.dpr, rot: ROT, page, uw: m.uw, uh: m.uh };
  if (Math.abs(cal.s - cal.sy) > 0.1) throw new Error(`calibration is not square: ${JSON.stringify(cal)}`);
  if (Math.abs(cal.s - cal.dev) > 0.15) log(`note: ${cal.s} screen px per CSS px but devicePixelRatio ${cal.dev} (page zoom?)`);
  return cal;
}

const R3 = (n) => Math.round(n * 1000) / 1000;
const KEY_SHOTS = /^(before-play|start-1200ms|playing-6000ms|tap-while-playing-800ms|paused-1500ms|seek-paused-1500ms|seek-playing-800ms|ending-3000ms)$/;
const adsSeen = [];
let botCheck = '';
let playbackSkipped = '';
const summary = [];

async function main() {
  // 1. Open the app in Mobile Safari. e2e-setup.html (same origin) sets the
  //    app's storage (onboarding done, Vietnamese, topics) and then loads the app.
  log('opening Safari');
  // Right after boot the simulator can still refuse (ETIMEDOUT): retry.
  for (let i = 1; ; i++) {
    try { await run('xcrun', ['simctl', 'openurl', UDID, `${BASE}/e2e-setup.html#${VIDEO}`], 60000); break; }
    catch (e) { if (i >= 4) throw e; log(`openurl failed (${e.message.split('\n')[0].slice(0, 120)}), retrying`); await sleep(15000); }
  }
  await connect();

  // 2. Wait for the YouTube player inside the app.
  let ready = false;
  for (let i = 0; i < 90 && !ready; i++) {
    ready = await soft(js(`const f = ${HOST}; return !!(f && f.contentWindow.player && f.contentWindow.player.getPlayerState);`));
    if (!ready) await sleep(1000);
  }
  if (!ready) { fail('the YouTube player never became ready'); await simShot('noplayer'); return; }
  log('player ready');
  if (ORIENT === 'landscape') await toLandscape();
  await sleep(2500);

  const cal = await calibrate();
  const b0 = await ytBox();
  if (!b0) throw new Error('no YouTube box');
  const shotBottom = cal.oy + (b0.y + b0.h + 120) * cal.s;
  log(`${DEVICE} ${ORIENT}: page ${cal.page.w}x${cal.page.h} at screen px (${cal.ox},${cal.oy}) of the upright capture (turned ${cal.rot}°), ${cal.s} px per CSS px, ${cal.dev} px per point; video box ${JSON.stringify(b0)}`);

  // A real finger tap: AXe sends a touch to the simulator, in iOS points.
  const tap = async (fx, fy) => {
    const b = (await ytBox()) || b0;
    const x = b.cx + b.cw * fx, y = b.cy + b.ch * fy;
    // Upright screen point, then AXe's point: AXe takes points in the device's
    // native (portrait) frame, so a turned screen needs the inverse turn
    // (measured on CI: iPad, rotate left, capture turned 90°).
    const ux = (cal.ox + x * cal.s) / cal.dev, uy = (cal.oy + y * cal.s) / cal.dev;
    const uw = cal.uw / cal.dev, uh = cal.uh / cal.dev; // upright screen size in points
    const [px, py] = ROT === 90 ? [uy, uw - ux] : ROT === 270 ? [uh - uy, ux] : [ux, uy];
    log(`touch tap at page ${Math.round(x)},${Math.round(y)} = upright point ${Math.round(ux)},${Math.round(uy)} = device point ${Math.round(px)},${Math.round(py)} (${fx},${fy} of the video)`);
    for (let i = 1; ; i++) {
      try { await run('axe', ['tap', '-x', String(Math.round(px)), '-y', String(Math.round(py)), '--udid', UDID], 20000); break; }
      catch (e) { if (i >= 3) throw e; log(`axe tap failed (${e.message.slice(0, 300)}), retrying`); await sleep(2000); }
    }
    lastTap = { x, y };
  };
  let lastTap = null;
  // The touch the page saw must land where the gate aimed (proves the
  // page -> screen -> AXe point mapping, also in landscape).
  const landed = (r) => !!(lastTap && r && r.ev.some((e) => {
    const m = /^touchend@(-?\d+),(-?\d+)(?! UNTRUSTED)/.exec(e);
    return m && !e.includes('UNTRUSTED') && Math.abs(m[1] - lastTap.x) <= 12 && Math.abs(m[2] - lastTap.y) <= 12;
  }));

  // Records what a tap does: the touch/pointer events the page receives, and the
  // player calls the app makes (with the page's user-activation state).
  await js(`const f = ${HOST}; const w = f.contentWindow;
    window.__e2eEv = []; w.__e2eCalls = [];
    for (const t of ['touchend', 'pointerup', 'click']) window.addEventListener(t, () => { window.__e2eInGesture = true; setTimeout(() => { window.__e2eInGesture = false; }, 0); }, true);
    for (const t of ['touchstart', 'touchend', 'pointerdown', 'pointerup', 'click']) window.addEventListener(t, (e) => {
      const p = (e.changedTouches && e.changedTouches[0]) || e;
      window.__e2eEv.push(t + (e.pointerType ? '/' + e.pointerType : '') + '@' + Math.round(p.clientX) + ',' + Math.round(p.clientY) + (e.isTrusted ? '' : ' UNTRUSTED') + ' on ' + ((e.target && e.target.tagName) || '?').toLowerCase());
    }, true);
    const act = (x) => (x.navigator.userActivation ? (x.navigator.userActivation.isActive ? 'active' : 'inactive') : 'n/a');
    for (const m of ['playVideo', 'pauseVideo', 'seekTo', 'loadVideoById', 'cueVideoById', 'mute', 'unMute']) {
      const o = w.player[m]; if (typeof o !== 'function') continue;
      w.player[m] = function () { w.__e2eCalls.push(m + '(' + [...arguments].join(',').slice(0, 30) + ') top ' + act(window) + ', frame ' + act(w) + (window.__e2eInGesture ? ', inside the touch handler' : ', after the touch handler')); return o.apply(this, arguments); };
    }
    return true;`);
  const tapReport = async (what) => {
    const r = await soft(js(`const f = ${HOST}; const w = f && f.contentWindow;
      const out = { ev: window.__e2eEv || [], calls: (w && w.__e2eCalls) || [] }; window.__e2eEv = []; if (w) w.__e2eCalls = []; return out;`));
    log(`${what}: page got ${r && r.ev.length ? r.ev.join(' | ') : 'NO touch/pointer events'}; app called ${r && r.calls.length ? r.calls.join(' | ') : 'no player method'}`);
    return r;
  };

  let shot = 0;
  async function check(label) {
    const name = `${VIDEO}-${String(++shot).padStart(2, '0')}-${label}`;
    const t0 = Date.now();
    const listUi = async () => { try { return await js(SHOWN_UI, { yt: true }); } catch (e) { log(`${name}: YouTube frame check failed: ${String(e.message).slice(0, 200)}`); return null; } };
    const ui = await listUi();
    const fb = await ytBox();
    const aPng = await simPng();
    fs.writeFileSync(`${OUT}/${name}.png`, aPng);
    // YouTube's controls can appear between the listing and the capture (a tap
    // wakes them): list again right after the capture and check both lists.
    const ui2 = await listUi();
    const st = await state(), t = await time();
    if (!ui || !ui2) fail(`${name}: could not inspect the YouTube frame, so this checkpoint is not verified`);
    for (const u of [ui, ui2]) {
      if (u && u.ad) adsSeen.push(`${name} (${u.adCls})`);
      if (u && /not a bot|sign in to confirm|content isn.t available|video unavailable/i.test(u.err || '')) botCheck = u.err;
    }
    const els = [...(ui ? ui.els : []), ...(ui2 ? ui2.els : [])];
    const fw = (ui || ui2 || {}).vw, fh = (ui || ui2 || {}).vh;
    if (els.length && !fb) fail(`${name}: YouTube shows ${els.length} elements but the video box could not be measured`);
    if (fb && fw && (Math.abs(fw - fb.w) > 2 || Math.abs(fh - fb.h) > 2)) fail(`${name}: the inspected YouTube frame is ${fw}x${fh} but the video box is ${Math.round(fb.w)}x${Math.round(fb.h)}: wrong frame inspected`);
    if (fb && fb.vis !== 'visible') fail(`${name}: the YouTube iframe is ${fb.vis}, so this checkpoint cannot see what the user sees`);
    const leakSet = new Set();
    if (els.length && fb) {
      // Second capture with only the YouTube iframe hidden, taken once the hide
      // has been painted (two animation frames) plus a margin for the
      // simulator's compositor. If the app covers the whole video (its poster,
      // its own error line), the two captures are equal: that is fully masked.
      // Captures the box with the YouTube iframe shown (a) and hidden (b).
      const pair = async (aRaw) => {
        const a = upright(aRaw);
        let b = null, control = null;
        try {
          const v = await setYtVisible(false);
          if (v !== 'hidden') throw new Error(`could not hide the YouTube iframe (${v})`);
          if (!(await painted())) throw new Error('the page never painted the hidden YouTube iframe');
          await sleep(300);
          b = upright(await simPng());
          control = diffInBox(a, b, { x: fb.x, y: fb.y, w: fb.w, h: fb.h }, cal);
        } finally {
          let v = null;
          for (let k = 0; k < 2 && v !== 'visible'; k++) v = await soft(setYtVisible(true));
          if (v !== 'visible') fail(`${name}: could not show the YouTube iframe again (${v}); later checkpoints would be blind`);
          else await painted();
        }
        return { a, b, control };
      };
      // A leak: a real share of the element's box (15%), or a clearly visible
      // patch of it (32x32 CSS px of strong change) on a large element.
      const minPatch = 32 * 32 * cal.s * cal.s;
      const leaksIn = ({ a, b }) => {
        const out = new Set();
        els.forEach((el, i) => {
          const sx = fb.w / fw, sy = fb.h / fh; // frame px -> page px (1:1 unless scaled)
          const d = diffInBox(a, b, { x: fb.x + el.x * sx, y: fb.y + el.y * sy, w: el.w * sx, h: el.h * sy }, cal);
          if ((d.changedFrac > 0.15 && d.mean > 6) || d.changed >= minPatch) out.add(i);
          el.diff = Math.max(el.diff || 0, Math.round(d.changedFrac * 100));
        });
        return out;
      };
      const first = await pair(aPng);
      log(`${name}: hiding the YouTube iframe changed ${Math.round(first.control.changedFrac * 1000) / 10}% of the video box`);
      const found = leaksIn(first);
      if (found.size) {
        // The app's own UI can change between the two captures (its play button
        // turning into a spinner as YouTube answers), which also shows up as a
        // difference. YouTube's chrome stays up for seconds, so a real leak is
        // still there in a second, fresh pair: only what leaks in both counts.
        const again = await simPng();
        const second = await pair(again);
        log(`${name}: rechecking ${found.size} suspect element(s): hiding the iframe now changed ${Math.round(second.control.changedFrac * 1000) / 10}% of the video box`);
        for (const el of els) el.diff = 0;
        const confirm = leaksIn(second);
        for (const i of found) if (confirm.has(i)) leakSet.add(i);
        if (leakSet.size < found.size) printShot(`${name}-recheck`, again, shotBottom);
      }
    }
    // Rects as a fraction of the YouTube video box: [left, top, width, height].
    const rows = els.map((el, i) => ({ c: el.cls.split(' ')[0] || el.tag, t: el.text, r: [R3(el.x / fw), R3(el.y / fh), R3(el.w / fw), R3(el.h / fh)], diff: el.diff, leak: leakSet.has(i) }));
    console.log(`E2E_UI ${JSON.stringify({ name, state: st, t, ad: ui ? ui.ad : null, err: ui ? ui.err : null, frame: fw ? [fw, fh] : null, box: fb, els: rows })}`);
    const leaks = [...new Set(rows.filter((r) => r.leak).map((r) => `${r.c || r.t} @${JSON.stringify(r.r)} (${r.diff}%)`))];
    log(`${name}: state ${st}, t=${t}, ad=${ui ? ui.ad : '?'}${ui && ui.err ? `, YouTube error: "${ui.err}"` : ''}, ${els.length} YouTube elements listed, ${leaks.length} visible through the mask (${Date.now() - t0} ms)`);
    summary.push({ name, st, t, ad: ui ? ui.ad : null, n: els.length, leaks: leaks.length, frame: !!(ui && ui2) });
    if (leaks.length) {
      fail(`${name}: YouTube UI visible: ${leaks.slice(0, 8).join('; ')}`);
      printShot(`${name}-LEAK`, aPng, shotBottom);
    } else if (KEY_SHOTS.test(label)) printShot(name, aPng, shotBottom);
    return st;
  }
  const at = async (label, ...delays) => { const t = Date.now(); for (const d of delays) { await sleep(Math.max(0, t + d - Date.now())); await check(`${label}-${d}ms`); } };

  await check('before-play');
  await tap(0.5, 0.5); // the app's play button, a real touch
  await at('start', 1200, 4500);
  let started = false;
  // Playing = state 1 and the clock moving (a cued video can sit at a resume point).
  for (let i = 0, prev = null; i < 12 && !started; i++) {
    const st = await state(), t = Number(await time());
    started = st === 1 && prev != null && Number.isFinite(t) && t > prev;
    prev = Number.isFinite(t) ? t : null;
    if (!started) await sleep(1000);
  }
  const tr = await tapReport('tap on the play button');
  log(`TOUCH TAP ON THE APP'S PLAY BUTTON ${started ? 'STARTED' : 'DID NOT START'} PLAYBACK (state ${await state()}, t=${await time()})`);
  if (!started && !botCheck) {
    const u = await soft(js(SHOWN_UI, { yt: true }));
    if (u && /not a bot|sign in to confirm|content isn.t available|video unavailable/i.test(u.err || '')) botCheck = u.err;
  }
  if (!started) {
    const touched = landed(tr);
    const called = !!(tr && tr.calls.some((c) => c.startsWith('playVideo(') && c.includes('top active')));
    if (botCheck) {
      // Quoc (2026-12-19): YouTube's bot check on a CI machine is not an app bug.
      // Playback is marked SKIPPED (checked by hand from a home connection); what
      // can still be checked here must pass: the real touch reached the app, the
      // app asked YouTube to play inside that touch, and no YouTube UI showed.
      playbackSkipped = botCheck;
      log(`PLAYBACK SKIPPED: YouTube blocked this test machine ("${botCheck}")`);
      if (!touched) fail(`the touch tap on the play button did not land where aimed (${JSON.stringify(lastTap)}; page got ${tr && tr.ev.length ? tr.ev.join(' | ') : 'nothing'})`);
      if (!called) fail(`the app did not call playVideo() during the tap's user gesture (app called ${tr && tr.calls.length ? tr.calls.join(' | ') : 'nothing'})`);
      await at('blocked', 3000);
      return;
    }
    fail(`a touch tap on the app's play button did not start the video (state ${await state()}; tap ${touched ? 'reached the page' : 'did NOT reach the page'}; app called ${tr && tr.calls.length ? tr.calls.join(' | ') : 'no player method'})`);
    await simShot('tap-did-not-start', shotBottom);
    return; // nothing after this can be checked without playback
  }
  await at('playing', 6000);
  await tap(0.2, 0.5); // the iPhone bug: a tap on the playing video
  await at('tap-while-playing', 300, 800, 2500);
  { const r = await tapReport('tap on the video'); if (!landed(r)) fail(`the tap on the playing video did not land where aimed (${JSON.stringify(lastTap)})`); }
  await tap(0.8, 0.25);
  await at('tap2-while-playing', 300, 2000);
  await tapReport('second tap on the video');
  await player('(player.pauseVideo(), 1)');
  await at('paused', 1500, 5000);
  await player('(player.seekTo(player.getCurrentTime() + 30, true), 1)');
  await at('seek-paused', 300, 1500);
  await player('(player.playVideo(), 1)');
  await at('resume', 1200, 3000);
  await player('(player.seekTo(player.getCurrentTime() + 20, true), 1)');
  await at('seek-playing', 300, 800, 3000);
  const dur = Number(await player('player.getDuration()')) || 0;
  if (dur > 30) {
    await player(`(player.seekTo(${dur - 4}, true), 1)`);
    await at('ending', 3000, 8000);
  }
  log('done');
}

try { await main(); } catch (e) {
  fail(`test crashed: ${String(e.stack || e).slice(0, 600)}`);
  await simShot('crash');
}
if (insp) insp.close();

console.log('\nCHECKPOINTS (state: 1 playing, 2 paused, 3 buffering, 5 cued, 0 ended, -1 unstarted):');
for (const s of summary) console.log(`  ${s.name.padEnd(40)} state ${String(s.st).padEnd(4)} t=${String(s.t).padEnd(7)} ad=${String(s.ad).padEnd(5)} shown=${String(s.n).padEnd(3)} visible=${s.leaks}${s.frame ? '' : '  (NO FRAME CHECK)'}`);
console.log(adsSeen.length ? `ADS SHOWN at: ${adsSeen.join(', ')}` : 'NO AD was shown in any checkpoint.');
function summaryLine(m) {
  if (process.env.GITHUB_STEP_SUMMARY) fs.appendFileSync(process.env.GITHUB_STEP_SUMMARY, `**Safari ${DEVICE} ${ORIENT}, ${VIDEO}**: ${m}\n\n`);
}
if (failures.length) {
  summaryLine(`❌ failed:\n${failures.map((f) => `- ${f}`).join('\n')}`);
  console.log(`\nFAILED (${failures.length}):`);
  for (const f of failures) console.log(' -', f);
  process.exit(1);
}
if (playbackSkipped) {
  console.log(`\nPASSED, PLAYBACK SKIPPED: ${VIDEO} on ${DEVICE} ${ORIENT}: YouTube blocked this test machine ("${playbackSkipped}"). The real tap landed where aimed, the app asked YouTube to play while the tap’s user activation was active, and no YouTube UI showed. Check playback by hand from a home connection.`);
  summaryLine('⚠️ passed, playback skipped (YouTube blocked the CI machine): check playback by hand');
} else {
  console.log(`\nPASSED: ${VIDEO} on ${DEVICE} ${ORIENT}: a tap starts the video and no YouTube UI is visible over the player (Safari, iOS Simulator).`);
  summaryLine('✅ passed: tap starts the video, no YouTube UI over the player');
}
process.exit(0);
