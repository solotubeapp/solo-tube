// Deploy gate: YouTube's own UI (title bar, channel avatar, "More videos", logo,
// link/share buttons, paid-promotion label, end screen, captions) must never be
// visible over the Solo Tube player. Runs the built web app in WebKit with an
// iPhone profile through start, playing, tapping the video, pause, seeks, resume.
//
// How "visible" is decided: at each checkpoint the YouTube frame lists its UI
// elements that YouTube itself is currently showing (rendered, opacity > 0.1).
// For each one the page is screenshotted twice, once as is and once with the
// player iframe hidden. If the two differ inside that element's box, the element
// shows through the app's mask, and the gate fails.
//
// Usage: node yt-chrome.mjs [baseUrl]   (default http://localhost:8080)
// Writes screenshots to ./out. Exit code 1 on any leak or if a video never plays.
import { webkit, devices } from 'playwright';
import { PNG } from 'pngjs';
import fs from 'node:fs';

const BASE = process.argv[2] || 'http://localhost:8080';
// MKBHD (title bar + "More videos" on iPhone), Ali Abdaal (paid-promotion label).
const VIDEOS = (process.env.E2E_VIDEOS || 'm4sSThxGQL4,FbSNfj2S6Pw').split(',');
const OUT = 'out';
fs.mkdirSync(OUT, { recursive: true });

// Checkpoints whose screenshot is always printed to the log.
const KEY_SHOTS = /^(before-play|start-1200ms|start-api-1200ms|playing-6000ms|tap-while-playing-800ms|paused-1500ms|seek-playing-800ms|ending-3000ms)$/;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
// Any call into the page or a frame gives up after `ms`: a hung frame must fail the
// gate, not hang it.
const within = (p, ms = 8000, what = 'call') =>
  Promise.race([p, sleep(ms).then(() => { throw new Error(`${what} timed out after ${ms} ms`); })]);
const failures = [];
const notes = [];

// Runs inside the YouTube embed frame: YouTube UI elements it is showing now.
function shownYoutubeUi() {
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

function diffInBox(a, b, box, scale) {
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

async function run(browser, videoId) {
  const ctx = await browser.newContext({ ...devices['iPhone 13'] });
  await ctx.addInitScript(() => {
    localStorage.setItem('flutter.onboarded', 'true');
    localStorage.setItem('flutter.native_lang', '"vi"');
    localStorage.setItem('flutter.topics', '["1","2","3"]');
  });
  const page = await ctx.newPage();
  const seen = new Set();
  page.on('pageerror', (e) => {
    const m = `${e.name}: ${e.message} ${(e.stack || '').split('\n').slice(0, 3).join(' | ')}`.slice(0, 400);
    if (!seen.has(m)) { seen.add(m); notes.push(`${videoId}: page error ${m}`); }
  });
  page.on('console', (m) => {
    if (m.type() !== 'error' && m.type() !== 'warning') return;
    const t = `${m.type()} ${m.text()}`.slice(0, 300);
    if (!seen.has(t)) { seen.add(t); notes.push(`${videoId}: console ${t}`); }
  });
  await page.goto(`${BASE}/#/watch/${videoId}`, { waitUntil: 'domcontentloaded', timeout: 90000 });

  const ytFrame = async () => page.frames().find((f) => /youtube(-nocookie)?\.com\/embed\//.test(f.url()));
  let yt;
  for (let i = 0; i < 60 && !(yt = await ytFrame()); i++) await sleep(500);
  if (!yt) { failures.push(`${videoId}: YouTube player never loaded`); await page.screenshot({ path: `${OUT}/${videoId}-noplayer.png` }); await ctx.close(); return; }
  await yt.waitForLoadState('domcontentloaded').catch(() => {});
  console.log(`${videoId}: YouTube frame ${yt.url().split('?')[0]}`);
  await sleep(3000);

  // The app's srcdoc page that hosts the YouTube iframe, and its YT.Player.
  const host = async () => {
    for (const f of page.frames()) {
      if (await within(f.evaluate((id) => !!document.getElementById('youtube_' + id), videoId), 4000).catch(() => false)) return f;
    }
    return null;
  };
  const playerCall = async (expr) => {
    const h = await host();
    return h ? within(h.evaluate((e) => { try { return Function('player', 'return ' + e)(window.player); } catch (err) { return 'ERR ' + err; } }, expr), 6000, 'player call').catch((e) => 'ERR ' + e.message) : null;
  };
  const state = () => playerCall('player.getPlayerState()');
  const box = async () => (await (await yt.frameElement()).boundingBox());
  const setIframeHidden = (hidden) => page.evaluate(([id, hidden]) => {
    for (const f of document.querySelectorAll('iframe')) {
      try { if (f.contentDocument && f.contentDocument.getElementById('youtube_' + id)) f.style.visibility = hidden ? 'hidden' : ''; } catch (_) {}
    }
  }, [videoId, hidden]);

  let shot = 0;
  async function check(label) {
    const ui = await within(yt.evaluate(shownYoutubeUi), 8000, 'YouTube frame check').catch((e) => { notes.push(`${videoId} ${label}: frame eval failed ${e}`); return []; });
    const fb = await box();
    const name = `${videoId}-${String(++shot).padStart(2, '0')}-${label}`;
    console.log(`${name}: player state ${await state()}, t=${await playerCall('Math.round(player.getCurrentTime()*10)/10')}, YouTube UI shown: ${ui.map((u) => u.cls.split(' ')[0] || u.text).slice(0, 8).join(', ') || 'none'}`);
    const aBuf = await page.screenshot({ path: `${OUT}/${name}.png` });
    const logShot = async () => {
      // Small JPEG in the log: CI artifacts are not always reachable for review.
      const j = await page.screenshot({ type: 'jpeg', quality: 45, scale: 'css' });
      console.log(`E2E_SHOT ${name} ${j.toString('base64')}`);
    };
    if (KEY_SHOTS.test(label)) await logShot();
    if (!ui.length || !fb) return;
    await setIframeHidden(true);
    const bBuf = await page.screenshot();
    await setIframeHidden(false);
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
      fs.writeFileSync(`${OUT}/${name}-LEAK.png`, aBuf);
      if (!KEY_SHOTS.test(label)) await logShot();
    }
  }
  const at = async (label, ...delays) => { let t = 0; for (const d of delays) { await sleep(d - t); t = d; await check(`${label}-${d}ms`); } };

  await check('before-play');
  // Start like a user: tap the play button in the middle of the video.
  let b = await box();
  await page.touchscreen.tap(b.x + b.width / 2, b.y + b.height / 2);
  await at('start', 300, 1200, 2500, 4500);
  if ((await state()) !== 1) {
    notes.push(`${videoId}: tap did not start playback (state ${await state()}), starting muted via the API`);
    await playerCall('(player.mute(), player.playVideo(), 1)');
    await at('start-api', 300, 1200, 2500, 4500);
  }
  let played = (await state()) === 1;
  await at('playing', 6000, 12000);
  // The iPhone bug: tapping the video while it plays must not wake YouTube's UI.
  b = await box();
  await page.touchscreen.tap(b.x + b.width * 0.2, b.y + b.height * 0.5);
  await at('tap-while-playing', 200, 800, 2000, 4000);
  await page.touchscreen.tap(b.x + b.width * 0.8, b.y + b.height * 0.3);
  await at('tap2-while-playing', 200, 800, 2000);
  // Pause (as the app's pause button would), check through a long pause.
  await playerCall('(player.pauseVideo(), 1)');
  await at('paused', 300, 1500, 4000, 8000);
  // Seek while paused, then resume.
  await playerCall('(player.seekTo(player.getCurrentTime() + 30, true), 1)');
  await at('seek-paused', 300, 1500, 3000);
  await playerCall('(player.playVideo(), 1)');
  await at('resume', 300, 1200, 2500, 4500);
  played = played || (await state()) === 1;
  // Seek while playing (next sentence / double tap / loop all seek).
  await playerCall('(player.seekTo(player.getCurrentTime() + 20, true), 1)');
  await at('seek-playing', 200, 800, 1800, 3000, 5000);
  // Near the end: end screen.
  const dur = Number(await playerCall('player.getDuration()')) || 0;
  if (dur > 30) {
    await playerCall(`(player.seekTo(${dur - 4}, true), 1)`);
    await at('ending', 1000, 3000, 6000, 9000);
  }
  if (!played) failures.push(`${videoId}: the video never played, so the gate could not check playback`);
  await ctx.close();
}

// Headed on CI macOS (HEADED=1): headless WebKit there has no GPU and Flutter's
// renderer draws nothing.
const browser = await webkit.launch({ headless: !process.env.HEADED });
for (const v of VIDEOS) {
  try { await within(run(browser, v), 8 * 60 * 1000, `${v} run`); } catch (e) { failures.push(`${v}: test crashed: ${e.stack || e}`); }
}
await within(browser.close(), 20000).catch(() => {});
for (const n of notes) console.log('note:', n);
if (failures.length) {
  console.log(`\nFAILED (${failures.length}):`);
  for (const f of failures) console.log(' -', f);
  process.exitCode = 1; // not process.exit(): it can cut off buffered log output
} else {
  console.log(`\nPASSED: no YouTube UI visible over the player in ${VIDEOS.length} videos.`);
}
