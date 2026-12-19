// Unit tests for the fake YouTube player (node --test). The API script runs in a vm
// context with a hand-driven clock and timers, so no browser is needed.

import assert from 'node:assert/strict';
import { mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import vm from 'node:vm';

import { AD_VIDEO_ID, catalogDurations, fakeApi, installFakeYoutube, parseAd, parseRefuse } from './fake-youtube.mjs';

/// Runs the API in a fresh page: returns the page and a clock to move forward.
function page(options, { readyDelay } = {}) {
  let now = 0;
  const timers = []; // {at, fn, every}
  const schedule = (fn, ms, every) => { timers.push({ at: now + (ms || 0), fn, every: every ? ms : 0 }); return timers.length; };
  const el = { id: 'player', replaceWith(f) { this.replacedBy = f; } };
  const window = { __readyDelay: readyDelay };
  window.parent = window;
  const context = {
    window,
    document: { getElementById: (id) => (id === el.id ? el : null), createElement: () => ({ style: {}, setAttribute() {}, remove() {} }) },
    performance: { now: () => now },
    setInterval: (fn, ms) => schedule(fn, ms, true),
    setTimeout: (fn, ms) => schedule(fn, ms, false),
    console,
  };
  vm.createContext(context);
  vm.runInContext(fakeApi(options), context);
  /// Moves the clock [ms] forward in 10 ms steps, running what is due.
  const tick = (ms) => {
    const end = now + ms;
    while (now < end) {
      now = Math.min(end, now + 10);
      for (const t of [...timers]) {
        if (t.at > now) continue;
        t.fn();
        if (t.every) t.at += t.every;
        else timers.splice(timers.indexOf(t), 1);
      }
    }
  };
  tick(0);
  return { window, el, tick };
}

/// A player of [p]'s page with its events recorded.
function player(p) {
  const events = [];
  const yt = new p.window.YT.Player('player', {
    events: {
      onReady: () => events.push('ready'),
      onStateChange: (e) => events.push(e.data),
      onPlaybackRateChange: (e) => events.push(`rate ${e.data}`),
      onError: (e) => events.push(`error ${e.data}`),
    },
  });
  return { yt, events };
}

const durations = { FbSNfj2S6Pw: 838, XBk9KywTIgk: 338 };

test('the duration is the catalog\'s for the loaded id, 0 for any other', () => {
  const p = page({ durations });
  const { yt, events } = player(p);
  assert.equal(yt.getDuration(), 0, 'nothing loaded');
  p.tick(40);
  assert.deepEqual(events, ['ready']);
  yt.cueVideoById('FbSNfj2S6Pw', 12);
  assert.equal(yt.getDuration(), 838);
  assert.equal(yt.getCurrentTime(), 12);
  assert.equal(yt.getPlayerState(), 5);
  yt.loadVideoById({ videoId: 'XBk9KywTIgk', startSeconds: 3 });
  assert.equal(yt.getDuration(), 338);
  yt.cueVideoById('notInCatalog');
  assert.equal(yt.getDuration(), 0, 'unknown: "not known yet", never a made-up length');
  assert.equal(yt.getVideoData().video_id, 'notInCatalog');
  assert.equal(p.el.replacedBy.id, 'player', 'an iframe of the same id takes the element\'s place');
  assert.equal(p.window.__yt.length, 1);
  assert.equal(p.window.__yt[0], yt);
});

test('the clock runs while playing, at the rate, and stops at the end', () => {
  const p = page({ durations: { short: 2 } });
  const { yt, events } = player(p);
  yt.cueVideoById('short');
  yt.playVideo();
  p.tick(1000);
  assert.ok(Math.abs(yt.getCurrentTime() - 1) < 0.06, String(yt.getCurrentTime()));
  yt.setPlaybackRate(2);
  assert.equal(yt.getPlaybackRate(), 2);
  p.tick(300);
  assert.ok(Math.abs(yt.getCurrentTime() - 1.6) < 0.12, String(yt.getCurrentTime()));
  yt.pauseVideo();
  p.tick(500);
  assert.ok(Math.abs(yt.getCurrentTime() - 1.6) < 0.12, 'paused: the clock holds');
  yt.playVideo();
  p.tick(1000);
  assert.equal(yt.getCurrentTime(), 2);
  assert.equal(yt.getPlayerState(), 0, 'ended');
  yt.seekTo(1);
  p.tick(200);
  assert.equal(yt.getCurrentTime(), 1);
  assert.equal(yt.getPlayerState(), 2, 'a seek after the end pauses');
  yt.seekTo(99);
  p.tick(200);
  assert.equal(yt.getCurrentTime(), 2, 'within the video');
  yt.stopVideo();
  assert.equal(yt.getPlayerState(), 5);
  assert.deepEqual(events.filter((e) => typeof e === 'number'), [5, 1, 2, 1, 0, 2, 5]);
  assert.ok(events.includes('rate 2'));
});

test('an unknown length never ends the video', () => {
  const p = page({ durations: {} });
  const { yt } = player(p);
  yt.loadVideoById('unknown0001');
  p.tick(5000);
  assert.equal(yt.getPlayerState(), 1);
  yt.seekTo(4000);
  p.tick(200);
  assert.equal(yt.getCurrentTime() >= 4000, true);
});

test('refuse: the video cues, but playing it fires the error and nothing plays', () => {
  const p = page({ durations, refuse: 150 });
  const { yt, events } = player(p);
  p.tick(40);
  yt.cueVideoById('FbSNfj2S6Pw');
  assert.equal(yt.getPlayerState(), 5);
  yt.playVideo();
  p.tick(1000);
  assert.equal(yt.getPlayerState(), 5);
  assert.equal(yt.getCurrentTime(), 0);
  yt.loadVideoById('XBk9KywTIgk');
  p.tick(1000);
  assert.equal(yt.getCurrentTime(), 0);
  assert.deepEqual(events, ['ready', 5, 'error 150', -1, 'error 150']);
});

test('parseRefuse', () => {
  assert.equal(parseRefuse(undefined), null);
  assert.equal(parseRefuse(''), null);
  assert.equal(parseRefuse('0'), null);
  assert.equal(parseRefuse('150'), 150);
  assert.throws(() => parseRefuse('bot'), /E2E_FAKE_REFUSE/);
});

test('no ad unless asked for', () => {
  const p = page({ durations });
  const { yt } = player(p);
  yt.loadVideoById('FbSNfj2S6Pw');
  p.tick(3000);
  assert.equal(yt.getVideoData().video_id, 'FbSNfj2S6Pw');
  assert.equal(yt.__f.inAd, false);
});

test('a pre-roll: another id, its own duration and clock, then the video from where it was', () => {
  const p = page({ durations, ad: { seconds: 2, at: 0 } });
  const { yt } = player(p);
  yt.cueVideoById('FbSNfj2S6Pw', 30);
  assert.equal(yt.getVideoData().video_id, 'FbSNfj2S6Pw', 'cued: no ad yet');
  yt.playVideo();
  assert.equal(yt.getVideoData().video_id, AD_VIDEO_ID);
  assert.equal(yt.getDuration(), 2);
  assert.equal(yt.getCurrentTime(), 0);
  yt.seekTo(100);
  p.tick(1000);
  assert.ok(yt.getCurrentTime() < 1.1, 'seeks are ignored during the ad');
  p.tick(1100);
  assert.equal(yt.getVideoData().video_id, 'FbSNfj2S6Pw');
  assert.equal(yt.getDuration(), 838);
  assert.ok(yt.getCurrentTime() >= 30 && yt.getCurrentTime() < 30.2, String(yt.getCurrentTime()));
  p.tick(1000);
  assert.ok(yt.getCurrentTime() > 30.8, 'the video plays on');
  assert.equal(yt.__f.inAd, false);
  // Once per video: the same video playing on has no second ad; a new one has.
  p.tick(3000);
  assert.equal(yt.getVideoData().video_id, 'FbSNfj2S6Pw');
  yt.loadVideoById('XBk9KywTIgk');
  assert.equal(yt.getVideoData().video_id, AD_VIDEO_ID);
});

test('a mid-roll starts when the clock reaches its time', () => {
  const p = page({ durations, ad: { seconds: 1, at: 5 } });
  const { yt } = player(p);
  yt.loadVideoById('XBk9KywTIgk', 4);
  p.tick(900);
  assert.equal(yt.getVideoData().video_id, 'XBk9KywTIgk');
  p.tick(200);
  assert.equal(yt.getVideoData().video_id, AD_VIDEO_ID);
  assert.ok(yt.getCurrentTime() < 0.2, 'the ad starts at 0:00');
  yt.pauseVideo();
  p.tick(3000);
  assert.equal(yt.getVideoData().video_id, AD_VIDEO_ID, 'a paused ad waits');
  yt.playVideo();
  p.tick(1100);
  assert.equal(yt.getVideoData().video_id, 'XBk9KywTIgk');
  assert.ok(yt.getCurrentTime() >= 5 && yt.getCurrentTime() < 5.3, String(yt.getCurrentTime()));
});

test('test hooks: set the clock, the id and the state; a slow onReady', () => {
  const p = page({ durations }, { readyDelay: 500 });
  const { yt, events } = player(p);
  p.tick(400);
  assert.deepEqual(events, [], 'not ready yet');
  p.tick(200);
  assert.deepEqual(events, ['ready']);
  yt.cueVideoById('FbSNfj2S6Pw');
  yt.__f.t = 42;
  assert.equal(yt.__f.t, 42);
  assert.equal(yt.getCurrentTime(), 42);
  yt.__f.video = 'other000001';
  assert.equal(yt.__f.video, 'other000001');
  assert.equal(yt.getVideoData().video_id, 'other000001');
  yt.__f.setState(3);
  assert.equal(yt.__f.state, 3);
  assert.equal(events.at(-1), 3);
  yt.mute();
  assert.equal(yt.isMuted(), true);
  yt.unMute();
  assert.equal(yt.isMuted(), false);
});

test('E2E_FAKE_AD: "<seconds>" or "<seconds>@<at>"', () => {
  assert.equal(parseAd(undefined), null);
  assert.equal(parseAd(''), null);
  assert.equal(parseAd('0'), null);
  assert.deepEqual(parseAd('15'), { seconds: 15, at: 0 });
  assert.deepEqual(parseAd('7.5@60'), { seconds: 7.5, at: 60 });
  assert.throws(() => parseAd('15s'), /E2E_FAKE_AD/);
  assert.throws(() => parseAd('@3'), /E2E_FAKE_AD/);
});

test('the catalog\'s durations, and none for a missing or broken catalog', () => {
  const dir = mkdtempSync(join(tmpdir(), 'fake-yt-'));
  const file = join(dir, 'catalog.json');
  writeFileSync(file, JSON.stringify({ videos: [{ id: 'a', duration_sec: 61 }, { id: 'b', duration_sec: 0 }, { id: 3, duration_sec: 9 }, null] }));
  assert.deepEqual(catalogDurations(file), { a: 61 });
  writeFileSync(file, '{');
  assert.deepEqual(catalogDurations(file), {});
  assert.deepEqual(catalogDurations(join(dir, 'missing.json')), {});
  const real = catalogDurations();
  assert.equal(real.FbSNfj2S6Pw, 838, 'the repo\'s catalog by default');
});

test('installFakeYoutube serves the API, the embed page and no thumbnails', async () => {
  const routes = [];
  const context = { route: async (re, handler) => routes.push({ re, handler }) };
  await installFakeYoutube(context, { durations: { x: 5 }, ad: { seconds: 3, at: 0 } });
  const serve = async (url) => {
    const r = routes.find(({ re }) => re.test(url));
    let out;
    await r.handler({ fulfill: (o) => { out = o; } });
    return out;
  };
  const api = await serve('https://www.youtube.com/iframe_api');
  assert.equal(api.contentType, 'text/javascript');
  assert.match(api.body, /"x":5/);
  assert.match(api.body, /"seconds":3/);
  assert.match((await serve('https://www.youtube-nocookie.com/embed/abc')).body, /<!doctype html>/);
  assert.equal((await serve('https://i.ytimg.com/vi/abc/0.jpg')).status, 404);
  // Defaults: the catalog and E2E_FAKE_AD.
  routes.length = 0;
  process.env.E2E_FAKE_AD = '4@10';
  try {
    await installFakeYoutube(context);
  } finally {
    delete process.env.E2E_FAKE_AD;
  }
  const body = (await serve('https://www.youtube.com/iframe_api')).body;
  assert.match(body, /"FbSNfj2S6Pw":838/);
  assert.match(body, /"seconds":4,"at":10/);
});
