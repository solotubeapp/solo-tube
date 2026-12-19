// Desktop browsers (Firefox, WebKit = the Safari engine, Chromium via Playwright; optionally the real Safari via safaridriver): the
// watch page and the Clips page at common laptop and desktop window sizes. For each size it
// records, as one JSON line per check (DESKTOP_FRAME {...}), where the player sits in the
// page, the 16:9 clip rectangle inside our player page, YouTube's frame and <video> in it,
// and any visible YouTube UI inside the clip rectangle; plus a screenshot.
// It reports facts and fails only on what is never acceptable: a picture cropped by the clip
// rectangle, or YouTube UI (other than its centre control, covered by our own button) in it.
// YouTube refuses to play on CI runners (bot check, "can't play here"), so by default the
// player is a stand-in (fake-youtube.mjs's API, catalog durations so it isn't taken for an ad) whose embed page is laid out like YouTube's:
// a 16:9 picture with a red edge, fitted (contain) in the frame, a top bar (title, 52 px),
// a paid-promotion label (64-122 px) and a bottom bar (50 px). Each browser then shows
// whether the crop keeps the whole picture and hides those bars. E2E_REAL_YOUTUBE=1 uses
// the real player (from a home IP).
//
// Usage: node desktop-frame.mjs <baseUrl> <shotsDir> <engine: firefox|webkit|chromium>
import { mkdirSync, writeFileSync, writeSync } from 'node:fs';
import { createServer } from 'node:http';
import { catalogDurations, fakeApi } from './fake-youtube.mjs';

const REAL = process.env.E2E_REAL_YOUTUBE === '1';
// YouTube's embed page, as far as layout goes: the picture fitted in the frame (contain),
// its chrome anchored to the frame's top and bottom edges.
const EMBED = `<!doctype html><html><head><style>
html,body{margin:0;height:100%;background:#000;overflow:hidden;font:14px sans-serif;color:#fff}
#pic{position:absolute;left:50%;top:50%;transform:translate(-50%,-50%);width:min(100vw,calc(100vh*16/9));height:min(100vh,calc(100vw*9/16));
 box-sizing:border-box;border:6px solid #f00;background:linear-gradient(135deg,#2a6,#26a);display:flex;align-items:center;justify-content:center;font-size:28px}
.ytp-chrome-top{position:absolute;left:0;right:0;top:0;height:52px;background:rgba(0,0,0,.6);padding:14px;box-sizing:border-box}
.ytwPlayerTopControlsLeftContentPaidContentOverlay{position:absolute;left:12px;top:64px;height:58px;width:180px;background:#333;padding:6px;box-sizing:border-box}
.ytp-chrome-bottom{position:absolute;left:0;right:0;bottom:0;height:50px;background:rgba(0,0,0,.6);padding:14px;box-sizing:border-box}
</style></head><body><div id="pic" data-w="1920" data-h="1080">PICTURE</div>
<div class="ytp-chrome-top">Video title</div><div class="ytwPlayerTopControlsLeftContentPaidContentOverlay">Includes paid promotion</div>
<div class="ytp-chrome-bottom">More videos · YouTube</div></body></html>`;
const API = fakeApi({ durations: catalogDurations() });
async function installFake(context) {
  await context.route(/^https:\/\/www\.youtube\.com\/iframe_api/, (r) => r.fulfill({ contentType: 'text/javascript', body: API }));
  await context.route(/^https:\/\/www\.youtube(-nocookie)?\.com\/embed\//, (r) => r.fulfill({ contentType: 'text/html', body: EMBED }));
}

const [base = 'https://solotube-preview.web.app', dir = 'desktop-shots', engine = 'firefox'] = process.argv.slice(2);
mkdirSync(dir, { recursive: true });
const SIZES = [
  [837, 840],
  [1280, 800],
  [1280, 600],
  [1440, 900],
  [1674, 996],
  [1920, 1080],
];
const ALL_PAGES = [
  ['watch', '/?v=cRDgnLa42PQ#/watch/cRDgnLa42PQ'],
  ['watch2x1', '/?v=m4sSThxGQL4#/watch/m4sSThxGQL4'],
  ['clips', '/#/clips'],
];
const PAGES = process.env.E2E_PAGES ? ALL_PAGES.filter(([n]) => process.env.E2E_PAGES.split(',').includes(n)) : ALL_PAGES;
const SETUP = `localStorage.setItem('flutter.onboarded','true');localStorage.setItem('flutter.native_lang','"vi"');localStorage.setItem('flutter.topics','["1","2","3"]');`;
const failures = [];
// Synchronous writes: a job killed by its timeout still shows how far it got.
const log = (line) => writeSync(1, line + '\n');
const report = (o) => log('DESKTOP_FRAME ' + JSON.stringify(o));
// A step that doesn't answer in [ms] (a frame stuck in WebKit) gives [fallback].
const within = (ms, promise, fallback = null) =>
  Promise.race([promise.catch(() => fallback), new Promise((r) => setTimeout(() => r(fallback), ms))]);

// Runs in our player page (about:srcdoc): the clip rectangle and YouTube's frame in it.
const PLAYER_PAGE = `(() => {
  const c = document.querySelector('.embed-container'); if (!c) return null;
  const f = c.querySelector('iframe'); const r = c.getBoundingClientRect(); const i = f.getBoundingClientRect();
  return { cls: document.documentElement.className, win: [innerWidth, innerHeight], clip: [r.x, r.y, r.width, r.height], yt: [i.x, i.y, i.width, i.height] };
})()`;
// Runs in YouTube's frame: the picture and any visible UI (frame coordinates).
const YOUTUBE = `(() => {
  const pic = document.getElementById('pic');
  if (pic) { const r = pic.getBoundingClientRect(); const seen = [];
    for (const e of document.querySelectorAll('.ytp-chrome-top,.ytwPlayerTopControlsLeftContentPaidContentOverlay,.ytp-chrome-bottom')) { const b = e.getBoundingClientRect(); seen.push({ s: e.className, c: e.className, r: [b.x, b.y, b.width, b.height].map(Math.round), o: 1, text: e.innerText }); }
    return { video: [r.x, r.y, r.width, r.height], vw: +pic.dataset.w, vh: +pic.dataset.h, fake: true, seen, body: '' }; }
  const v = document.querySelector('video'); const vr = v ? v.getBoundingClientRect() : null;
  const sel = ['.ytmVideoInfoHost', '[class*="PaidContentOverlay"]', '.ytp-chrome-top', '.ytp-chrome-bottom', '.ytp-title', '.ytp-watermark', '.ytp-youtube-button', '.ytp-pause-overlay', '.ytp-endscreen-content', '.ytp-ce-element', '.ytp-large-play-button', '.ytp-spinner', 'player-controls-middle-core-buttons', '.player-controls-background', '[class*="ytPlayerControlsContainerHost"] *', '.ytp-error'];
  const seen = [];
  for (const s of sel) for (const e of document.querySelectorAll(s)) {
    const r = e.getBoundingClientRect(); if (r.width < 4 || r.height < 4) continue;
    let o = 1, n = e, vis = true; while (n && n.nodeType === 1) { const cs = getComputedStyle(n); if (cs.display === 'none' || cs.visibility === 'hidden') { vis = false; break; } o *= +cs.opacity; n = n.parentElement; }
    if (!vis || o < 0.05) continue;
    const text = (e.innerText || '').trim().slice(0, 40);
    if (s.endsWith(' *') && !text && !e.querySelector('svg,img')) continue;
    seen.push({ s, c: String(e.className).slice(0, 60), r: [r.x, r.y, r.width, r.height].map(Math.round), o: +o.toFixed(2), text });
  }
  const body = (document.body.innerText || '').slice(0, 120);
  return { video: vr && [vr.x, vr.y, vr.width, vr.height], vw: v && v.videoWidth, vh: v && v.videoHeight, t: v && v.currentTime, paused: v && v.paused, ready: v && v.readyState, seen, body };
})()`;

function judge(o) {
  const out = { ...o, verdict: [] };
  const p = o.player, y = o.youtube;
  if (!p) { out.verdict.push('NO_PLAYER_PAGE'); return out; }
  if (/bot|unavailable|isn.t available|Sign in/i.test(y?.body || '')) { out.verdict.push('BLOCKED'); return out; }
  // The clip rectangle in YouTube's frame coordinates.
  const cx = p.clip[0] - p.yt[0], cy = p.clip[1] - p.yt[1], cw = p.clip[2], ch = p.clip[3];
  if (Math.abs(cw / ch - 16 / 9) > 0.02) out.verdict.push(`CLIP_NOT_16_9 ${cw.toFixed(1)}x${ch.toFixed(1)}`);
  if (y?.video && y.vw) {
    // The picture inside the <video> element (object-fit contain/cover by YouTube).
    const [vx, vy, vW, vH] = y.video;
    const ar = y.vw / y.vh;
    let pw = vW, ph = vW / ar; if (ph > vH) { ph = vH; pw = vH * ar; }
    const px = vx + (vW - pw) / 2, py = vy + (vH - ph) / 2;
    const lost = Math.max(0, cx - px) + Math.max(0, px + pw - (cx + cw)) + Math.max(0, cy - py) + Math.max(0, py + ph - (cy + ch));
    out.picture = [px, py, pw, ph].map((n) => Math.round(n));
    if (lost > 2) out.verdict.push(`PICTURE_CROPPED ${lost.toFixed(1)}px`);
  }
  for (const s of y?.seen || []) {
    const [x, yy, w, h] = s.r;
    const inside = x < cx + cw && x + w > cx && yy < cy + ch && yy + h > cy;
    if (!inside) continue;
    // YouTube's centre control is covered by our own opaque button for 5.5 s.
    const centre = Math.abs(x + w / 2 - (cx + cw / 2)) < 40 && Math.abs(yy + h / 2 - (cy + ch / 2)) < 40 && w <= 90;
    out.verdict.push(`${centre ? 'centre(covered)' : 'YOUTUBE_UI'} ${s.s} ${s.c} ${s.text}`.trim());
  }
  if (o.box && o.column) out.sideBars = Math.round((o.column - o.box[2]) / 2);
  return out;
}

async function playwrightRun(kind) {
  const pw = await import('playwright');
  log(`launching ${kind}`);
  const browser = await pw[kind].launch({ timeout: 60_000 });
  log(`launched ${kind} ${browser.version()}`);
  try {
    for (const [w, h] of SIZES) {
      for (const [name, path] of PAGES) {
        const ctx = await browser.newContext({ viewport: { width: w, height: h }, deviceScaleFactor: 1 });
        await ctx.addInitScript(SETUP);
        if (!REAL) await installFake(ctx);
        const p = await ctx.newPage();
        p.setDefaultTimeout(30_000);
        const notes = [];
        p.on('pageerror', (e) => notes.push('pageerror ' + String(e.message).slice(0, 200)));
        p.on('console', (m) => { if (m.type() === 'error' || m.type() === 'warning') notes.push(m.type() + ' ' + m.text().slice(0, 200)); });
        try {
          log(`${kind} ${w}x${h} ${name}: open`);
          await p.goto(base + path, { timeout: 60_000, waitUntil: 'domcontentloaded' });
          let fe = null;
          for (let i = 0; i < 30 && !fe; i++) { await p.waitForTimeout(1000); fe = await within(5000, p.$('iframe')); }
          await p.waitForTimeout(3000);
          if (!fe) {
            report({ engine: kind, size: [w, h], page: name, verdict: ['NO_PLAYER'], notes: notes.slice(0, 15) });
            failures.push(`${kind} ${w}x${h} ${name}: no player`);
            await within(15_000, p.screenshot({ path: `${dir}/${kind}-${w}x${h}-${name}-noplayer.png` }));
            continue;
          }
          const box0 = await within(5000, fe.boundingBox());
          if (box0) await within(5000, p.mouse.click(box0.x + box0.width / 2, box0.y + box0.height / 2));
          for (const at of [2, 8]) {
            await p.waitForTimeout(at === 2 ? 2000 : 6000);
            fe = (await within(5000, p.$('iframe'))) || fe;
            const box = await within(5000, fe.boundingBox());
            const src = p.frames().find((f) => f.url() === 'about:srcdoc');
            const yt = p.frames().find((f) => /youtube(-nocookie)?\.com\/embed/.test(f.url()));
            const player = src ? await within(10_000, src.evaluate(PLAYER_PAGE)) : null;
            const youtube = yt ? await within(10_000, yt.evaluate(YOUTUBE), { err: 'no answer' }) : null;
            const column = await within(5000, p.evaluate(() => Math.min(innerWidth, 840)), 0);
            const o = judge({ engine: kind, size: [w, h], page: name, at, box: box && [box.x, box.y, box.width, box.height].map(Math.round), column, player, youtube });
            report(o);
            for (const v of o.verdict) if (/PICTURE_CROPPED|YOUTUBE_UI|CLIP_NOT|NO_PLAYER/.test(v)) failures.push(`${kind} ${w}x${h} ${name} +${at}s: ${v}`);
            await within(15_000, p.screenshot({ path: `${dir}/${kind}-${w}x${h}-${name}-${at}s.png` }));
          }
        } catch (e) {
          report({ engine: kind, size: [w, h], page: name, error: String(e).slice(0, 200) });
          failures.push(`${kind} ${w}x${h} ${name}: ${String(e).slice(0, 120)}`);
        } finally {
          await within(10_000, ctx.close());
        }
      }
    }
  } finally {
    await browser.close();
  }
}

// The real Safari can't have its requests routed, so it opens the site through a local
// proxy of [base] that swaps YouTube's IFrame API for the stand-in. The stand-in's embed
// page is served from another origin (127.0.0.1 vs localhost), so it stays cross-origin
// to our player page, as YouTube is.
async function fakeProxy(base, port = 4310, embedPort = 4311) {
  const api = API.replace("'https://www.youtube.com/embed/'", `'http://127.0.0.1:${embedPort}/embed/'`);
  createServer((req, res) => { res.writeHead(200, { 'content-type': 'text/html' }); res.end(EMBED); }).listen(embedPort);
  createServer(async (req, res) => {
    try {
      if (req.url.startsWith('/__fake/iframe_api')) { res.writeHead(200, { 'content-type': 'text/javascript' }); return res.end(api); }
      const r = await fetch(base + req.url);
      const type = r.headers.get('content-type') || 'application/octet-stream';
      let body = Buffer.from(await r.arrayBuffer());
      if (req.url.includes('player.html')) body = Buffer.from(body.toString('utf8').replace('https://www.youtube.com/iframe_api', `http://localhost:${port}/__fake/iframe_api`));
      res.writeHead(r.status, { 'content-type': type });
      res.end(body);
    } catch (e) {
      res.writeHead(502); res.end(String(e));
    }
  }).listen(port);
  return `http://localhost:${port}`;
}

async function safariRun() {
  const site = REAL ? base : await fakeProxy(base);
  log(`safari: site ${site}`);
  const probe = await within(30_000, fetch(site + '/').then((r) => `${r.status} ${r.headers.get('content-type')}`), 'no answer');
  log(`safari: proxy answers ${probe}`);
  const { Builder } = await import('selenium-webdriver');
  log('safari: starting the driver');
  const driver = await within(90_000, new Builder().forBrowser('safari').build());
  if (!driver) { log('safari: the driver did not start'); failures.push('safari: driver did not start'); return; }
  log('safari: driver started');
  await driver.manage().setTimeouts({ pageLoad: 60_000, script: 30_000 });
  try {
    for (const [w, h] of SIZES.filter(([sw]) => [837, 1440, 1920].includes(sw))) {
      // The window's outer size; the page gets a little less (title bar).
      await driver.manage().window().setRect({ width: w, height: h + 80, x: 0, y: 0 });
      for (const [name, path] of PAGES) {
        log(`safari ${w}x${h} ${name}: open`);
        try {
          await driver.get(site + '/');
          await driver.executeScript(SETUP);
          await driver.get(site + path);
          await driver.sleep(12_000);
          const frames = await driver.findElements({ css: 'iframe' });
          if (!frames.length) { report({ engine: 'safari', size: [w, h], page: name, verdict: ['NO_PLAYER'] }); failures.push(`safari ${w}x${h} ${name}: no player`); continue; }
          const fe = frames[0];
          const r0 = await driver.executeScript('const r=arguments[0].getBoundingClientRect();return [r.x,r.y,r.width,r.height]', fe);
          await driver.actions().move({ x: Math.round(r0[0] + r0[2] / 2), y: Math.round(r0[1] + r0[3] / 2) }).click().perform();
          for (const at of [2, 8]) {
            await driver.sleep(at === 2 ? 2000 : 6000);
            const box = await driver.executeScript('const r=arguments[0].getBoundingClientRect();return [r.x,r.y,r.width,r.height]', fe);
            const column = await driver.executeScript('return Math.min(innerWidth, 840)');
            let player = null, youtube = null;
            try {
              await driver.switchTo().frame(fe);
              player = await driver.executeScript('return ' + PLAYER_PAGE);
              const inner = await driver.findElements({ css: '.embed-container iframe' });
              if (inner.length) {
                await driver.switchTo().frame(inner[0]);
                youtube = await driver.executeScript('return ' + YOUTUBE).catch((e) => ({ err: String(e).slice(0, 80) }));
              }
            } finally {
              await driver.switchTo().defaultContent();
            }
            const o = judge({ engine: 'safari', size: [w, h], page: name, at, box: box.map(Math.round), column, player, youtube });
            report(o);
            for (const v of o.verdict) if (/PICTURE_CROPPED|YOUTUBE_UI|CLIP_NOT|NO_PLAYER/.test(v)) failures.push(`safari ${w}x${h} ${name} +${at}s: ${v}`);
            writeFileSync(`${dir}/safari-${w}x${h}-${name}-${at}s.png`, await driver.takeScreenshot(), 'base64');
          }
        } catch (e) {
          report({ engine: 'safari', size: [w, h], page: name, error: String(e).slice(0, 200) });
          failures.push(`safari ${w}x${h} ${name}: ${String(e).slice(0, 120)}`);
        }
      }
    }
  } finally {
    await driver.quit();
  }
}

if (engine === 'safari') await safariRun();
else await playwrightRun(engine);
if (failures.length) {
  console.error(`FAILED (${failures.length}):\n - ${failures.join('\n - ')}`);
  process.exit(1);
}
console.log('desktop-frame: all checks passed');
process.exit(0); // the local proxy (Safari) would keep the process alive
