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
import { webkit } from 'playwright';
import fs from 'node:fs';
import { sleep, iphoneContext, isYoutubeEmbed, chromeChecker, checkAt } from './gate-lib.mjs';

const BASE = process.argv[2] || 'http://localhost:8080';
// MKBHD (title bar + "More videos" on iPhone), Ali Abdaal (paid-promotion label).
const VIDEOS = (process.env.E2E_VIDEOS || 'm4sSThxGQL4,FbSNfj2S6Pw').split(',');
const OUT = 'out';
fs.mkdirSync(OUT, { recursive: true });

// Checkpoints whose screenshot is always printed to the log.
const KEY_SHOTS = /^(before-play|start-1200ms|start-api-1200ms|playing-6000ms|tap-while-playing-800ms|paused-1500ms|seek-playing-800ms|ending-3000ms)$/;
// Any call into the page or a frame gives up after `ms`: a hung frame must fail the
// gate, not hang it.
const within = (p, ms = 8000, what = 'call') =>
  Promise.race([p, sleep(ms).then(() => { throw new Error(`${what} timed out after ${ms} ms`); })]);
const failures = [];
const notes = [];

async function run(browser, videoId) {
  const ctx = await iphoneContext(browser);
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

  const ytFrame = async () => page.frames().find(isYoutubeEmbed);
  let yt;
  for (let i = 0; i < 60 && !(yt = await ytFrame()); i++) await sleep(500);
  if (!yt) { failures.push(`${videoId}: YouTube player never loaded`); await page.screenshot({ path: `${OUT}/${videoId}-noplayer.png` }); await ctx.close(); return; }
  await yt.waitForLoadState('domcontentloaded').catch(() => {});
  console.log(`${videoId}: YouTube frame ${yt.url().split('?')[0]}`);
  await sleep(3000);

  // The app's srcdoc page that hosts the YouTube iframe, and its YT.Player.
  const host = async () => {
    for (const f of page.frames()) {
      if (await within(f.evaluate((id) => !!document.getElementById('youtube_' + id.replaceAll('-', '_')), videoId), 4000).catch(() => false)) return f;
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
      try { if (f.contentDocument && f.contentDocument.getElementById('youtube_' + id.replaceAll('-', '_'))) f.style.visibility = hidden ? 'hidden' : ''; } catch (_) {}
    }
  }, [videoId, hidden]);

  const check = chromeChecker({ page, yt, hideIframe: setIframeHidden, prefix: videoId, out: OUT, keyShots: KEY_SHOTS, failures, notes });
  const at = checkAt(check);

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
