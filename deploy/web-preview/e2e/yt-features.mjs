// Deploy gate for the wave 2 players that use the embedded YouTube player besides
// the full player (yt-chrome.mjs): the Clips tab and Dictation. Real WebKit with an
// iPhone profile, like yt-chrome.mjs (Linux WebKit cannot play YouTube; this runs on
// the macOS gate job).
//
// Clips:   the clip plays from its start; at its end it loops back to the start (not
//          once per position tick, and never plays on past the end); the Replay button
//          goes back to the start; the next clip, swiped to after 30 s, plays from its
//          start; YouTube's own UI is never visible over the clips (start, loops, tap to
//          pause, resume, next clip).
// Dictation: Play plays the sentence and stops by itself at its end; Replay seeks
//          back to the sentence start; the next sentence of the same video starts at
//          its own start (the one the app shows after Check).
//
// Usage: node yt-features.mjs [baseUrl]   (default http://localhost:8080)
// Env:   E2E_DICTATION_VIDEO (default m4sSThxGQL4), E2E_ONLY=clips|dictation,
//        E2E_BROWSER=chromium (harness check where WebKit / YouTube are missing).
// Writes screenshots to ./out. Exit code 1 on any failure.
import { webkit, chromium } from 'playwright';
import fs from 'node:fs';
import { sleep, iphoneContext, isYoutubeEmbed, chromeChecker, checkAt } from './gate-lib.mjs';

const BASE = (process.argv[2] || 'http://localhost:8080').replace(/\/$/, '');
const DICTATION_VIDEO = process.env.E2E_DICTATION_VIDEO || 'm4sSThxGQL4';
const ONLY = process.env.E2E_ONLY || '';
const OUT = 'out';
fs.mkdirSync(OUT, { recursive: true });

const KEY_SHOTS = /^(clip-start-1200ms|loop-1-800ms|loop-2-800ms|tap-pause-1500ms|resume-1200ms|replay-800ms)$/;
const failures = [];
const notes = [];

// --- helpers -----------------------------------------------------------------

// The app's srcdoc page that hosts a YouTube iframe (it holds the YT.Player).
const hostOf = (yt) => yt.parentFrame();

// Evaluates `expr` (a JS expression over `player`) in the host page of `yt`.
const playerCall = async (yt, expr) => {
  const h = hostOf(yt);
  if (!h) return null;
  return h.evaluate((e) => {
    try { return window.player ? Function('player', 'return ' + e)(window.player) : null; } catch (err) { return 'ERR ' + err; }
  }, expr).catch(() => null);
};
const stateOf = (yt) => playerCall(yt, 'player.getPlayerState()');
const timeOf = async (yt) => Number(await playerCall(yt, 'player.getCurrentTime()'));

async function waitFor(fn, ms, step = 200) {
  const end = Date.now() + ms;
  for (;;) {
    const v = await fn();
    if (v) return v;
    if (Date.now() > end) return null;
    await sleep(step);
  }
}

// Hides / shows the iframe that hosts `yt`'s player in the page.
const hideIframeOf = (yt) => async (hidden) => {
  const el = await hostOf(yt).frameElement();
  await el.evaluate((e, h) => { e.style.visibility = h ? 'hidden' : ''; }, hidden);
};

// Flutter web draws on a canvas; its semantics tree (turned on here) exposes the
// app's buttons and text to Playwright as accessible elements.
async function enableSemantics(page) {
  await waitFor(() => page.evaluate(() => !!document.querySelector('flt-semantics-placeholder, flt-semantics-host')), 30000, 300);
  await page.evaluate(() => {
    const p = document.querySelector('flt-semantics-placeholder');
    if (p) { p.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true })); p.dispatchEvent(new PointerEvent('pointerup', { bubbles: true })); p.click(); }
  });
  await sleep(500);
}

// Taps (touch, so the browser counts it as a user gesture) the button whose
// accessible name starts with `name` (Flutter adds the child's text after a label).
async function tapButton(page, name, { timeout = 15000 } = {}) {
  const b = page.getByRole('button', { name: new RegExp('^' + name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')) }).first();
  await b.waitFor({ state: 'visible', timeout });
  const r = await b.boundingBox();
  await page.touchscreen.tap(r.x + r.width / 2, r.y + r.height / 2);
}

// A vertical swipe (finger moving up by `dy` px) as touch pointer events on the
// Flutter view, which is what Flutter's gestures listen to.
async function swipeUp(page, x, y, dy) {
  await page.evaluate(async ([x, y, dy]) => {
    const target = document.elementFromPoint(x, y) || document.body;
    const ev = (type, cy) => target.dispatchEvent(new PointerEvent(type, {
      pointerId: 7, pointerType: 'touch', isPrimary: true, clientX: x, clientY: cy, screenX: x, screenY: cy,
      buttons: type === 'pointerup' ? 0 : 1, button: 0, pressure: type === 'pointerup' ? 0 : 0.5, bubbles: true, cancelable: true, composed: true,
    }));
    ev('pointerdown', y);
    for (let i = 1; i <= 12; i++) { await new Promise((r) => setTimeout(r, 16)); ev('pointermove', y - (dy * i) / 12); }
    ev('pointerup', y - dy);
  }, [x, y, dy]);
}

// All text the app shows, as its semantics tree exposes it.
const appTexts = (page) => page.evaluate(() => {
  const out = [];
  for (const el of document.querySelectorAll('flt-semantics, flt-semantics-host *')) {
    const t = (el.getAttribute('aria-label') || '') + ' ' + (el.childElementCount === 0 ? el.textContent || '' : '');
    if (t.trim()) out.push(t.trim());
  }
  return out;
});

const norm = (s) => s.toLowerCase().normalize('NFKD').replace(/[^\p{L}\p{N}\s]/gu, ' ').split(/\s+/).filter(Boolean);

// Starts playback like a learner (a tap on `target`), else through the API, muted.
async function ensurePlaying(yt, label, tap) {
  if ((await waitFor(async () => (await stateOf(yt)) === 1, 4000)) || !tap) return (await stateOf(yt)) === 1;
  await tap();
  if (await waitFor(async () => (await stateOf(yt)) === 1, 5000)) return true;
  notes.push(`${label}: the tap did not start playback (state ${await stateOf(yt)}), starting muted via the API`);
  await playerCall(yt, '(player.mute(), player.playVideo(), 1)');
  return !!(await waitFor(async () => (await stateOf(yt)) === 1, 6000));
}

// --- Clips -------------------------------------------------------------------

async function clips(browser) {
  const all = await fetch(`${BASE}/data/clips.json`).then((r) => r.json()).then((j) => j.clips).catch((e) => { failures.push(`clips: data/clips.json not readable (${e})`); return null; });
  if (!all) return;
  const ctx = await iphoneContext(browser);
  // The swipe hint animation is not part of this test.
  await ctx.addInitScript(() => localStorage.setItem('flutter.settings', JSON.stringify(JSON.stringify({ clips_swipe_hint: true }))));
  const page = await ctx.newPage();
  page.on('pageerror', (e) => notes.push(`clips: page error ${e.message} ${(e.stack || '').split('\n').slice(0, 3).join(' | ')}`));
  await page.goto(`${BASE}/#/clips`);

  // The current clip's player: the YouTube frame nearest the top of the screen
  // (the next clip's player waits below it).
  const current = async () => {
    let best = null, bestY = Infinity;
    for (const f of page.frames().filter(isYoutubeEmbed)) {
      const b = await (await f.frameElement()).boundingBox().catch(() => null);
      if (b && b.y > -10 && b.y < page.viewportSize().height / 2 && b.y < bestY) { best = f; bestY = b.y; }
    }
    return best;
  };
  const yt = await waitFor(current, 30000, 500);
  if (!yt) { failures.push('clips: no YouTube player on the Clips tab'); await page.screenshot({ path: `${OUT}/clips-noplayer.png` }); await ctx.close(); return; }
  if (!(await waitFor(async () => (await stateOf(yt)) !== null, 20000))) { failures.push('clips: the YouTube API never got ready'); await ctx.close(); return; }
  const frameBox = async () => (await yt.frameElement()).boundingBox();
  const tapVideo = async (fx = 0.5, fy = 0.5) => { const b = await frameBox(); await page.touchscreen.tap(b.x + b.width * fx, b.y + b.height * fy); };

  const check = chromeChecker({ page, yt, hideIframe: hideIframeOf(yt), prefix: 'clip', out: OUT, keyShots: KEY_SHOTS, failures, notes });
  const at = checkAt(check);

  if (!(await ensurePlaying(yt, 'clips', () => tapVideo()))) { failures.push('clips: the clip never played, so the gate could not check it'); await ctx.close(); return; }
  const videoId = await playerCall(yt, 'player.getVideoData().video_id');
  const t0 = await timeOf(yt);
  const clip = all.filter((c) => c.video_id === videoId).sort((a, b) => Math.abs(a.start_sec - t0) - Math.abs(b.start_sec - t0))[0];
  if (!clip || Math.abs(clip.start_sec - t0) > 4) { failures.push(`clips: playing ${videoId} at ${t0}s, which is not the start of any clip`); await ctx.close(); return; }
  const { start_sec: start, end_sec: end } = clip;
  console.log(`clips: clip ${clip.id} (${videoId} ${start}-${end}s) started at ${t0.toFixed(2)}s`);
  await at('clip-start', 300, 1200, 2500, 4500);

  // The end of the clip: it must loop back to the start.
  for (const n of [1, 2]) {
    await playerCall(yt, `(player.seekTo(${end - 3}, true), 1)`);
    let nearEnd = false, looped = false, past = null;
    const deadline = Date.now() + 12000;
    while (Date.now() < deadline) {
      const t = await timeOf(yt);
      if (t >= end - 1.2) nearEnd = true;
      if (t > end + 2) { past = t; break; }
      if (nearEnd && t < start + 4) { looped = true; break; }
      await sleep(150);
    }
    if (past !== null) failures.push(`clips: loop ${n}: played on past the clip end (${past.toFixed(1)}s > ${end}s)`);
    else if (!looped) failures.push(`clips: loop ${n}: did not loop back to the start (${start}s) within 12 s of reaching the end (${end}s)`);
    else console.log(`clips: loop ${n} back to ${(await timeOf(yt)).toFixed(2)}s`);
    await at(`loop-${n}`, 200, 800, 1800, 3000);
    if ((await stateOf(yt)) !== 1) notes.push(`clips: loop ${n}: not playing after the loop (state ${await stateOf(yt)})`);
  }

  // A tap pauses (the iPhone bug: a tap must not wake YouTube's UI), another resumes.
  await tapVideo(0.2, 0.5);
  await at('tap-pause', 300, 1500, 4000);
  if ((await stateOf(yt)) !== 2) notes.push(`clips: a tap on the video did not pause it (state ${await stateOf(yt)})`);
  await tapVideo(0.8, 0.4);
  await at('resume', 300, 1200, 2500);

  // Replay: back to the clip start.
  await enableSemantics(page);
  await playerCall(yt, `(player.seekTo(${start + (end - start) / 2}, true), 1)`);
  await sleep(1500);
  try {
    await tapButton(page, 'Replay clip');
    const t = await waitFor(async () => { const v = await timeOf(yt); return v >= start - 0.5 && v <= start + 2.5 ? v : null; }, 4000, 150);
    if (t === null) failures.push(`clips: Replay did not go back to the clip start (${start}s); at ${(await timeOf(yt)).toFixed(1)}s`);
    await at('replay', 200, 800, 1800);
  } catch (e) {
    failures.push(`clips: Replay button not found (${e.message.split('\n')[0]})`);
  }

  // The next clip, after more than 30 s on this one (its player was created ahead of
  // time; it must still play from its start when swiped to).
  const vp = page.viewportSize();
  await swipeUp(page, vp.width / 2, vp.height * 0.75, vp.height * 0.5);
  const next = await waitFor(async () => { const f = await current(); return f && f !== yt ? f : null; }, 8000, 300);
  if (!next) {
    failures.push('clips: swiping up did not bring the next clip');
  } else if (!(await ensurePlaying(next, 'clips: next clip', null))) {
    failures.push('clips: the next clip (swiped to after 30 s on the first) never played');
  } else {
    const v2 = await playerCall(next, 'player.getVideoData().video_id');
    const t2 = await timeOf(next);
    const c2 = all.filter((c) => c.video_id === v2).sort((a, b) => Math.abs(a.start_sec - t2) - Math.abs(b.start_sec - t2))[0];
    if (!c2 || Math.abs(c2.start_sec - t2) > 6) failures.push(`clips: the next clip plays ${v2} at ${t2}s, not from a clip start`);
    else console.log(`clips: next clip ${c2.id} (${v2}) playing from ${t2.toFixed(2)}s`);
    const checkNext = chromeChecker({ page, yt: next, hideIframe: hideIframeOf(next), prefix: 'clip2', out: OUT, keyShots: KEY_SHOTS, failures, notes });
    await checkAt(checkNext)('next-clip', 300, 1200, 2500);
  }
  await ctx.close();
}

// --- Dictation ---------------------------------------------------------------

async function dictation(browser) {
  const cues = await fetch(`${BASE}/data/subs/${DICTATION_VIDEO}.vi.json`).then((r) => r.json()).then((j) => j.cues).catch((e) => { failures.push(`dictation: subtitles of ${DICTATION_VIDEO} not readable (${e})`); return null; });
  if (!cues) return;
  const ctx = await iphoneContext(browser);
  const page = await ctx.newPage();
  page.on('pageerror', (e) => notes.push(`dictation: page error ${e.message} ${(e.stack || '').split('\n').slice(0, 3).join(' | ')}`));
  await page.goto(`${BASE}/#/dictation?video=${DICTATION_VIDEO}`);
  await enableSemantics(page);
  const yt = await waitFor(async () => page.frames().find(isYoutubeEmbed), 30000, 500);
  if (!yt) { failures.push('dictation: no YouTube player on the dictation screen'); await page.screenshot({ path: `${OUT}/dictation-noplayer.png` }); await ctx.close(); return; }
  if (!(await waitFor(async () => (await stateOf(yt)) !== null, 20000))) { failures.push('dictation: the YouTube API never got ready'); await ctx.close(); return; }

  // Plays the sentence through `action` (a tap); returns where it played from (read
  // shortly after the start, once the app's seek has landed) and where it stopped.
  async function playSentence(label, action) {
    const before = await timeOf(yt);
    await action();
    if (!(await waitFor(async () => (await stateOf(yt)) === 1, 6000))) {
      // WebKit may refuse sound from a tap that reaches the player indirectly: start
      // it muted from where the app put it (the app still stops it at the end).
      notes.push(`dictation: ${label}: the tap did not start playback (state ${await stateOf(yt)}), starting muted via the API`);
      await playerCall(yt, '(player.mute(), player.playVideo(), 1)');
      if (!(await waitFor(async () => (await stateOf(yt)) === 1, 6000))) { failures.push(`dictation: ${label}: the sentence never played`); return null; }
    }
    await sleep(400);
    const from = await timeOf(yt);
    const stoppedAt = await waitFor(async () => ([0, 2].includes(await stateOf(yt)) ? timeOf(yt) : null), 15000, 150);
    if (stoppedAt === null) { failures.push(`dictation: ${label}: still playing 15 s later: it never stopped at the sentence end`); await playerCall(yt, '(player.pauseVideo(), 1)'); return null; }
    console.log(`dictation: ${label}: was at ${before.toFixed(2)}s, played ${from.toFixed(2)}s -> stopped ${stoppedAt.toFixed(2)}s`);
    if (stoppedAt - from > 12) failures.push(`dictation: ${label}: played ${(stoppedAt - from).toFixed(1)} s, longer than any sentence`);
    return { from, stoppedAt };
  }

  // The sentence the app is on, read from its answer after Check (any typed text
  // shows the right sentence). Returns the start of the subtitle line it begins with.
  async function sentenceStart(label, near) {
    const box = page.getByRole('textbox').filter({ visible: true }).first();
    await box.waitFor({ state: 'visible', timeout: 10000 });
    await box.tap();
    await sleep(400); // the field takes focus
    await page.keyboard.type('zzqx');
    await tapButton(page, 'Check');
    // The answer: what was typed (marked wrong), then the sentence on its own line
    // (review #28), or both in one label.
    const text = await waitFor(async () => {
      const texts = await appTexts(page);
      const typed = texts.findIndex((t) => t.includes('qx'));
      if (typed < 0) return null;
      if (norm(texts[typed]).filter((w) => !w.includes('qx')).length > 2) return texts[typed];
      return texts.slice(typed + 1).find((t) => !t.includes('qx') && norm(t).length > 2) || null;
    }, 6000, 300);
    if (!text) { failures.push(`dictation: ${label}: could not read the sentence after Check`); return null; }
    const words = norm(text).filter((w) => !w.includes('qx')).slice(0, 4).join(' ');
    const starts = cues.filter((c) => norm(c.en).join(' ').startsWith(words)).map((c) => c.s);
    if (!starts.length) { failures.push(`dictation: ${label}: "${words}..." matches no subtitle line`); return null; }
    return starts.sort((a, b) => Math.abs(a - near) - Math.abs(b - near))[0];
  }

  const first = await playSentence('first sentence', () => tapButton(page, 'Play sentence'));
  if (first) {
    const replay = await playSentence('Replay', () => tapButton(page, 'Replay the sentence'));
    if (replay && Math.abs(replay.from - first.from) > 1.5) {
      failures.push(`dictation: Replay started at ${replay.from.toFixed(1)}s, not at the sentence start (${first.from.toFixed(1)}s)`);
    }
    const s1 = await sentenceStart('first sentence', first.from);
    if (s1 !== null && Math.abs(first.from - s1) > 1.5) failures.push(`dictation: the first sentence played from ${first.from.toFixed(1)}s; it starts at ${s1}s`);
    // Next sentence (same video): plays at once, from its own start.
    const next = await playSentence('next sentence', () => tapButton(page, 'Next sentence'));
    if (next) {
      const s2 = await sentenceStart('next sentence', next.from);
      if (s2 !== null && Math.abs(next.from - s2) > 1.5) {
        failures.push(`dictation: the next sentence played from ${next.from.toFixed(1)}s; it starts at ${s2}s (the last one stopped at ${first.stoppedAt.toFixed(1)}s)`);
      }
    }
  }
  await page.screenshot({ path: `${OUT}/dictation-end.png` });
  await ctx.close();
}

// --- main --------------------------------------------------------------------

const browser = await (process.env.E2E_BROWSER === 'chromium' ? chromium : webkit).launch();
for (const [name, fn] of [['clips', clips], ['dictation', dictation]]) {
  if (ONLY && ONLY !== name) continue;
  try { await fn(browser); } catch (e) { failures.push(`${name}: test crashed: ${e.stack || e}`); }
}
await browser.close();
for (const n of notes) console.log('note:', n);
if (failures.length) {
  console.log(`\nFAILED (${failures.length}):`);
  for (const f of failures) console.log(' -', f);
  process.exit(1);
}
console.log('\nPASSED: clips loop at their end, Replay works, dictation plays and replays each sentence from its start, no YouTube UI visible.');
