// Host side of the native Android lane. The integration test runs inside the app on
// the emulator (app/integration_test/android_test.dart) and calls this server at
// http://10.0.2.2:8765 (the emulator's address for the host) whenever it wants a
// screenshot or a YouTube-UI check. The test waits for the answer, so every check
// sees the app exactly at the step that asked for it.
//
//   GET /shot?name=..   adb screencap -> out/NAME.png; if a YouTube player is on
//                        screen, the YouTube-UI check below runs as well
//   GET /check?name=..  YouTube-UI check (answers JSON: player state, time, leaks)
//   GET /fail?msg=..    the test reports a failed step
//   GET /summary        prints every checkpoint and failure; 200 = passed, 500 = failed
//
// The YouTube-UI check, natively: the player is an Android WebView. The app is a
// debug build, so its WebViews can be inspected over the DevTools protocol (the
// test turns WebView debugging on: youtube_player_iframe turns it off for every new
// player). Through `adb forward` to the WebView's devtools socket we evaluate, in an
// isolated world of the YouTube embed frame, the same element listing as the web
// gate (common.mjs SHOWN_UI): which of YouTube's own elements (title bar, channel
// avatar, "More videos", copy-link, logo, captions, ...) YouTube is showing now.
// For each, the real screen (adb screencap, i.e. exactly what the user sees with
// Flutter's mask composited over the WebView) is compared with a second screencap
// taken while the YouTube iframe is hidden. A difference inside the element's box
// means the element shows through the app's mask. A pixel/OCR check alone could not
// tell YouTube's title from the video picture; the DOM alone cannot tell whether
// Flutter's mask covers it. Together they are exact.
import http from 'node:http';
import fs from 'node:fs';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import WebSocket from 'ws';
import { PNG } from 'pngjs';
import { SHOWN_UI, leakCheck, printShot, log, sleep, within, R3, mkOut } from './common.mjs';

const execFileP = promisify(execFile);
const PORT = Number(process.env.PORT || 8765);
const OUT = mkOut(process.env.OUT || 'out-native');
const PKG = process.env.APP_ID || 'com.solotube.solo_tube';
const FWD_PORT = 9333;

const failures = [];
const summary = [];
const botWall = new Set(); // checkpoints where YouTube showed its bot check
let printed = 0;

async function adb(args, { timeout = 30000, binary = false } = {}) {
  const { stdout } = await execFileP('adb', args, { timeout, maxBuffer: 200 * 1024 * 1024, encoding: binary ? 'buffer' : 'utf8' });
  return stdout;
}
async function screencap() {
  for (let i = 1; ; i++) {
    try {
      const png = await adb(['exec-out', 'screencap', '-p'], { timeout: 45000, binary: true });
      if (png.length > 1000) return png;
      throw new Error(`screencap returned ${png.length} bytes`);
    } catch (e) { if (i >= 3) throw e; log(`screencap failed (${e.message}), retrying`); await sleep(1000); }
  }
}

// ---- DevTools protocol to the app's WebView ----
let fwdPid = null;
async function forward() {
  const pid = (await adb(['shell', 'pidof', PKG])).trim().split(/\s+/)[0];
  if (!pid) throw new Error(`${PKG} is not running`);
  const unix = await adb(['shell', 'cat', '/proc/net/unix']);
  const socks = [...unix.matchAll(/@(webview_devtools_remote_\d+)/g)].map((m) => m[1]);
  const sock = socks.find((s) => s.endsWith(`_${pid}`));
  if (!sock) throw new Error(`no WebView devtools socket for pid ${pid} (sockets: ${[...new Set(socks)].join(', ') || 'none'})`);
  if (fwdPid !== pid) {
    await adb(['forward', `tcp:${FWD_PORT}`, `localabstract:${sock}`]);
    fwdPid = pid;
    log(`forwarded tcp:${FWD_PORT} to ${sock}`);
  }
}
async function targets() {
  const r = await within(fetch(`http://127.0.0.1:${FWD_PORT}/json/list`), 8000, 'devtools /json/list');
  return r.json();
}
class Cdp {
  constructor(url) { this.url = url; this.id = 0; this.pending = new Map(); }
  open() {
    return within(new Promise((res, rej) => {
      this.ws = new WebSocket(this.url, { perMessageDeflate: false });
      this.ws.on('open', res); this.ws.on('error', rej);
      this.ws.on('message', (m) => {
        const d = JSON.parse(m);
        if (d.id && this.pending.has(d.id)) { const p = this.pending.get(d.id); this.pending.delete(d.id); d.error ? p.rej(new Error(`${d.error.message}`)) : p.res(d.result); }
      });
      this.ws.on('close', () => { for (const p of this.pending.values()) p.rej(new Error('devtools socket closed')); this.pending.clear(); });
    }), 8000, 'devtools connect');
  }
  send(method, params = {}) {
    const id = ++this.id;
    return within(new Promise((res, rej) => { this.pending.set(id, { res, rej }); this.ws.send(JSON.stringify({ id, method, params })); }), 10000, method);
  }
  close() { try { this.ws.close(); } catch (_) {} }
}
async function evalIn(cdp, expression, contextId) {
  const r = await cdp.send('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true, ...(contextId ? { contextId } : {}) });
  if (r.exceptionDetails) throw new Error(`eval: ${r.exceptionDetails.exception?.description || r.exceptionDetails.text}`.slice(0, 200));
  return r.result.value;
}

// The visible WebView that hosts a YouTube player: its CDP session, its screen
// rectangle (from the target description) and the YouTube frame's execution context.
async function attachPlayer(q = {}) {
  await forward();
  const list = await targets();
  const pages = list.filter((t) => t.type === 'page' && t.webSocketDebuggerUrl);
  // Several WebViews can hold a player (a page left under the current one, a player
  // being disposed). Pick the one on screen that plays the video the test asked for,
  // then the one whose screen rectangle matches the player's.
  const cands = [];
  for (const t of pages) {
    let desc = {};
    try { desc = JSON.parse(t.description || '{}'); } catch (_) {}
    if (desc.attached === false || desc.visible === false) continue;
    const cdp = new Cdp(t.webSocketDebuggerUrl);
    try {
      await cdp.open();
      const url = await evalIn(cdp, `(() => { try { return typeof player !== 'undefined' && player && typeof player.getPlayerState === 'function' ? String(player.getVideoUrl ? player.getVideoUrl() : 'player') : null; } catch (e) { return 'player'; } })()`);
      if (url == null) { cdp.close(); continue; }
      cands.push({ cdp, desc, target: t, url });
    } catch (e) { cdp.close(); log(`target ${t.id}: ${e.message}`); }
  }
  const score = (c) => {
    let sc = 0;
    if (q.id && c.url.includes(q.id)) sc += 1000;
    if (q.l != null && typeof c.desc.screenY === 'number') sc -= Math.abs(c.desc.screenY - Number(q.t) * Number(q.dpr)) / 10;
    return sc;
  };
  cands.sort((a, b) => score(b) - score(a));
  const best = cands[0] || null;
  for (const c of cands.slice(1)) c.cdp.close();
  if (best && cands.length > 1) log(`${cands.length} WebViews with a player; using ${best.url} at ${best.desc.screenX},${best.desc.screenY}`);
  if (best && q.id && !best.url.includes(q.id)) log(`WARNING: no WebView plays ${q.id} (using ${best.url})`);
  if (!best) return null;
  const { cdp } = best;
  const { frameTree } = await cdp.send('Page.getFrameTree');
  const walk = (n, acc = []) => { acc.push(n.frame); for (const c of n.childFrames || []) walk(c, acc); return acc; };
  const yt = walk(frameTree).find((f) => /youtube(-nocookie)?\.com\/embed\//.test(f.url));
  if (!yt) { best.ytCtx = null; return best; }
  const { executionContextId } = await cdp.send('Page.createIsolatedWorld', { frameId: yt.id, worldName: 'e2e-ui-check' });
  best.ytCtx = executionContextId;
  best.ytUrl = yt.url;
  return best;
}

// One checkpoint. `q` carries the Flutter-side rectangle of the player (logical px)
// and the device pixel ratio, used only if the WebView target has no screen rect.
async function check(name, q, { quiet = false } = {}) {
  const t0 = Date.now();
  let p = null;
  try { p = await attachPlayer(q); } catch (e) { log(`${name}: devtools: ${e.message}`); }
  if (!p) {
    const png = await screencap();
    fs.writeFileSync(`${OUT}/${name}.png`, png);
    if (quiet) return { name, player: false };
    // After YouTube refused this video the app replaces the player with its "video
    // unavailable" page, so there is no webview left to inspect: that follows from
    // the bot check.
    const vid = name.slice(0, 11); // YouTube ids are 11 characters (and may contain '-')
    const refused = [...botWall].some((b) => b.slice(0, 11) === vid);
    const msg = `${refused ? 'BLOCKED (YouTube refused this video, the app replaced the player with its "video unavailable" page): ' : ''}${name}: could not inspect the YouTube player (no debuggable WebView with a player)`;
    failures.push(msg);
    log(msg);
    printShot(`${name}-NOPLAYER`, png);
    return { name, player: false, error: msg };
  }
  const { cdp } = p;
  try {
    let ui = null;
    if (p.ytCtx) {
      try { ui = await evalIn(cdp, `(() => {${SHOWN_UI}})()`, p.ytCtx); } catch (e) { log(`${name}: YouTube frame eval failed: ${e.message}`); }
    }
    const info = await evalIn(cdp, `(() => { const f = document.querySelector('iframe'); const r = f ? f.getBoundingClientRect() : null;
      let st = null, t = null, dur = null; try { st = player.getPlayerState(); t = Math.round(player.getCurrentTime() * 10) / 10; dur = player.getDuration(); } catch (e) {}
      return { box: r && { x: r.left, y: r.top, w: r.width, h: r.height }, dpr: devicePixelRatio, iw: innerWidth, ih: innerHeight, st, t, dur }; })()`);
    // Where the WebView is on the screen, in screen pixels.
    const d = p.desc;
    let wv;
    // The test's own rectangle of the player widget (the platform view) is exact;
    // the WebView's devtools description has been seen at 0,0 for a WebView that sat
    // lower on the screen.
    if (q.l != null) {
      const s = Number(q.dpr); wv = { x: q.l * s, y: q.t * s, w: q.w * s, h: q.h * s, src: 'flutter' };
      if (typeof d.screenY === 'number' && Math.abs(d.screenY - wv.y) > 4) log(`${name}: devtools puts the WebView at ${d.screenX},${d.screenY}, Flutter at ${Math.round(wv.x)},${Math.round(wv.y)}; using Flutter's`);
    } else if (typeof d.screenX === 'number' && d.width > 0) wv = { x: d.screenX, y: d.screenY, w: d.width, h: d.height, src: 'devtools' };
    else wv = { x: 0, y: 0, w: info.iw * info.dpr, h: info.ih * info.dpr, src: 'assumed' };
    const s = wv.w / info.iw; // screen px per WebView CSS px
    const els = ui ? ui.els : [];
    let leakIdx = new Set(), aPng;
    const hide = (h) => evalIn(cdp, `document.querySelector('iframe').style.visibility = '${h ? 'hidden' : ''}'`);
    if (els.length && info.box) {
      const r = await leakCheck(els, (el) => ({ x: wv.x + (info.box.x + el.x) * s, y: wv.y + (info.box.y + el.y) * s, w: el.w * s, h: el.h * s }),
        screencap, () => hide(true), () => hide(false).catch(() => {}));
      leakIdx = r.leaks; aPng = r.aPng;
      fs.writeFileSync(`${OUT}/${name}-hidden.png`, r.bPng);
    } else aPng = await screencap();
    fs.writeFileSync(`${OUT}/${name}.png`, aPng);
    const rows = els.map((el, i) => ({ c: el.cls.split(' ')[0] || el.tag, t: el.text, r: ui ? [R3(el.x / ui.vw), R3(el.y / ui.vh), R3(el.w / ui.vw), R3(el.h / ui.vh)] : null, diff: el.diff, leak: leakIdx.has(i) }));
    const leaks = rows.filter((r) => r.leak).map((r) => `${r.c}${r.t ? ` "${r.t}"` : ''} @${JSON.stringify(r.r)} (${r.diff}% visible)`);
    console.log(`E2E_UI ${JSON.stringify({ name, state: info.st, t: info.t, ad: ui ? ui.ad : null, err: ui ? ui.err : null, wv, frame: ui ? [ui.vw, ui.vh] : null, els: rows })}`);
    log(`${name}: state ${info.st}, t=${info.t}, ${ui ? `${els.length} YouTube elements shown` : 'NO YouTube frame check'}${ui && ui.err ? `, YouTube error "${ui.err}"` : ''}${ui && ui.ad ? ', AD showing' : ''}, ${leaks.length} visible through the mask (WebView ${wv.src} ${Math.round(wv.x)},${Math.round(wv.y)} ${Math.round(wv.w)}x${Math.round(wv.h)}; ${Date.now() - t0} ms)`);
    if (ui && /not a bot|Sign in to confirm|content isn.t available|Video unavailable/i.test(ui.err || '')) botWall.add(name);
    summary.push({ name, st: info.st, t: info.t, n: els.length, leaks: leaks.length, frame: !!ui, ad: ui ? ui.ad : null });
    const bottom = wv.y + wv.h + 200;
    if (!ui && !quiet) {
      const refused = [...botWall].some((b) => b.slice(0, 11) === name.slice(0, 11));
      failures.push(`${refused ? 'BLOCKED (YouTube refused this video): ' : ''}${name}: the YouTube frame could not be inspected`);
    }
    if (leaks.length) {
      failures.push(`${name}: YouTube UI visible over the player: ${leaks.slice(0, 8).join('; ')}`);
      fs.writeFileSync(`${OUT}/${name}-LEAK.png`, aPng);
      printShot(`native-${name}-LEAK`, aPng, { div: 2, top: Math.max(0, wv.y - 100), bottom });
    } else if (printed < 60) { printed++; printShot(`native-${name}`, aPng, { div: 4 }); }
    return { name, player: true, state: info.st, t: info.t, dur: info.dur, shown: rows.map((r) => r.c), leaks, err: ui ? ui.err : null, ad: ui ? ui.ad : null };
  } finally { cdp.close(); }
}

async function shot(name, q) {
  // A screen with a player on it gets the YouTube-UI check too.
  const r = await check(name, q, { quiet: true });
  if (!r.player) {
    log(`${name}: screenshot`);
    summary.push({ name, st: '-', t: '-', n: '-', leaks: 0, frame: false, plain: true });
    if (printed < 60) { printed++; printShot(`native-${name}`, fs.readFileSync(`${OUT}/${name}.png`), { div: 4 }); }
  }
  return r;
}

// Failures other than what YouTube's bot check on the runner explains. The app reports
// "BLOCKED: <id>" when YouTube refused a video; after that it shows its "video
// unavailable" page instead of the player, so nothing is left to inspect for that id.
function realFailures() {
  const refusedIds = new Set(failures.map((f) => /BLOCKED: (.{11}):/.exec(f)?.[1]).filter(Boolean));
  const followsRefusal = (f) => /could not inspect the YouTube player|the YouTube frame could not be inspected/.test(f) && refusedIds.has(f.slice(0, 11));
  return failures.filter((f) => !/BLOCKED/.test(f) && !followsRefusal(f));
}

function report() {
  const lines = ['', 'CHECKPOINTS (state: -1 unstarted, 0 ended, 1 playing, 2 paused, 3 buffering, 5 cued):'];
  for (const s of summary) lines.push(`  ${s.name.padEnd(44)} ${s.plain ? 'screenshot' : `state ${String(s.st).padEnd(4)} t=${String(s.t).padEnd(7)} ad=${String(s.ad).padEnd(5)} shown=${String(s.n).padEnd(3)} visible=${s.leaks}${s.frame ? '' : '  (no frame check)'}`}`);
  if (botWall.size) lines.push('', `YOUTUBE BOT CHECK: YouTube refused playback on this runner ("Sign in to confirm you're not a bot") at ${botWall.size} checkpoints, e.g. ${[...botWall].slice(0, 3).join(', ')}. Not an app bug, but nothing that needs playback was verified.`);
  if (failures.length) {
    lines.push('', `FAILED (${failures.length}):`); for (const f of failures) lines.push(` - ${f}`);
    const real = realFailures();
    lines.push('', real.length ? `VERDICT: FAILED, ${real.length} failure(s) besides YouTube's bot check${botWall.size ? ' (some may follow from it: no playback, no subtitles)' : ''}` : 'VERDICT: BLOCKED: everything that could run passed, but YouTube refused playback on this runner');
  }
  else lines.push('', `PASSED: ${summary.filter((s) => !s.plain).length} player checkpoints, no YouTube UI visible over the player; every step passed.`);
  return lines.join('\n');
}

let queue = Promise.resolve();
const server = http.createServer((req, res) => {
  const u = new URL(req.url, 'http://x');
  const q = Object.fromEntries(u.searchParams);
  const name = (q.name || 'unnamed').replace(/[^\w.-]+/g, '_');
  // One request at a time: checks must not interleave their screencaps.
  queue = queue.then(async () => {
    let body = '', code = 200;
    try {
      if (u.pathname === '/shot') body = JSON.stringify(await within(shot(name, q), 120000, 'shot'));
      else if (u.pathname === '/check') body = JSON.stringify(await within(check(name, q), 120000, 'check'));
      else if (u.pathname === '/fail') { failures.push(`app test: ${q.msg}`); log(`TEST FAILURE: ${q.msg}`); body = 'ok'; }
      else if (u.pathname === '/log') { log(`test: ${q.msg}`); body = 'ok'; }
      else if (u.pathname === '/summary') { body = report(); code = realFailures().length ? 500 : 200; /* bot check alone = skipped (owner, 2026-12-19) */ console.log(body); }
      else if (u.pathname === '/ping') body = 'pong';
      else { code = 404; body = 'unknown'; }
    } catch (e) {
      code = 500; body = `ERR ${e.message}`;
      log(`${u.pathname} ${name}: ${e.stack || e}`);
      if (u.pathname === '/check') failures.push(`${name}: check crashed: ${e.message}`);
    }
    res.writeHead(code, { 'content-type': 'text/plain' }); res.end(body);
  });
});
server.listen(PORT, '0.0.0.0', () => log(`native host listening on :${PORT}, screenshots in ${OUT}`));
