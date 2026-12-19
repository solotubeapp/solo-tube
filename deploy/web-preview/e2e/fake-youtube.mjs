// A stand-in for YouTube's IFrame API, for checking the gate scripts and the app's
// player logic where YouTube can't be reached or played (Linux containers, CI on
// Linux). Enabled with E2E_FAKE_YOUTUBE=1. It serves `iframe_api` and the embed
// page; its YT.Player keeps a clock that runs while "playing" (at the set rate),
// applies seeks after a short delay like the real player, fires the same events, and
// replaces the player's element with an iframe of the same id, as YouTube does.
// It shows no YouTube UI, so the "no YouTube UI visible" checks pass trivially with
// it: those need the real player (the macOS WebKit gate job).
//
// Durations: getDuration() is the catalog's `duration_sec` for the loaded id (from
// ../data/catalog.json), 0 ("not known yet") for any other id. The app's ad detector
// compares the two, so a made-up duration would make every video look like an ad
// (QA round 7 iPad L6).
//
// Ads, only when asked for (E2E_FAKE_AD, or the `ad` option): `E2E_FAKE_AD=15` plays a
// 15 s ad before each video; `E2E_FAKE_AD=15@60` plays it when the clock reaches
// 1:00 (a mid-roll). During the ad the player reports another video id
// (`fakeAd00001`), the ad's duration and its own clock from 0, as YouTube does; then
// it goes back to the video where it was.
//
// YouTube refusing playback, only when asked for (E2E_FAKE_REFUSE, or the `refuse`
// option): `E2E_FAKE_REFUSE=150` cues videos as usual, but asking one to play fires
// onError with that code and nothing plays, as YouTube's bot check ("Sign in to
// confirm you're not a bot") does on CI runners.
//
// Test hooks, on the page: `window.__yt` lists the players; `player.__f` reads the
// state and sets the clock (`t`), the id (`video`) or the state (`setState`), to
// simulate a frozen clock or buffering; `window.__readyDelay` (ms) delays onReady, to
// simulate a slow player.

import { readFileSync } from 'node:fs';

export const AD_VIDEO_ID = 'fakeAd00001';

/// The catalog's durations by video id ({} when the catalog can't be read).
export function catalogDurations(path = new URL('../data/catalog.json', import.meta.url)) {
  try {
    const catalog = JSON.parse(readFileSync(path, 'utf8'));
    const out = {};
    for (const v of catalog.videos || []) {
      if (v && typeof v.id === 'string' && Number(v.duration_sec) > 0) out[v.id] = Number(v.duration_sec);
    }
    return out;
  } catch {
    return {};
  }
}

/// `E2E_FAKE_AD` as an ad: "15" (a 15 s pre-roll), "15@60" (a mid-roll at 1:00), or
/// null for none. Anything else is an error, so a typo doesn't silently test nothing.
export function parseAd(value) {
  if (value == null || value === '' || value === '0') return null;
  const m = /^(\d+(?:\.\d+)?)(?:@(\d+(?:\.\d+)?))?$/.exec(String(value).trim());
  if (!m || Number(m[1]) <= 0) throw new Error(`E2E_FAKE_AD: expected "<seconds>" or "<seconds>@<at>", got "${value}"`);
  return { seconds: Number(m[1]), at: m[2] == null ? 0 : Number(m[2]) };
}

/// `E2E_FAKE_REFUSE` as an error code (e.g. 150), or null for none.
export function parseRefuse(value) {
  if (value == null || value === '' || value === '0') return null;
  if (!/^\d+$/.test(String(value).trim())) throw new Error(`E2E_FAKE_REFUSE: expected a YouTube error code such as 150, got "${value}"`);
  return Number(value);
}

/// The IFrame API script, with [durations] (by id), [ad] ({seconds, at} or null) and
/// [refuse] (an error code fired instead of playing, or null).
export function fakeApi({ durations = {}, ad = null, refuse = null } = {}) {
  return `(() => {
  const REFUSE = ${JSON.stringify(refuse)};
  const DURS = ${JSON.stringify(durations)};
  const AD = ${JSON.stringify(ad)};
  const AD_ID = ${JSON.stringify(AD_VIDEO_ID)};
  const S = { UNSTARTED: -1, ENDED: 0, PLAYING: 1, PAUSED: 2, BUFFERING: 3, CUED: 5 };
  function Player(id, opts) {
    const el = typeof id === 'string' ? document.getElementById(id) : id;
    const f = document.createElement('iframe');
    f.id = el.id;
    f.setAttribute('allow', 'autoplay');
    f.style.border = '0';
    el.replaceWith(f);
    const ev = (opts && opts.events) || {};
    let video = '', t = 0, state = S.UNSTARTED, rate = 1, muted = false, last = performance.now();
    // The ad in progress: the video's id and time to go back to. adDone: the ad has
    // played for this video.
    let inAd = null, adDone = false;
    const dur = () => (inAd ? AD.seconds : DURS[video] || 0);
    const fire = (name, data) => { try { ev[name] && ev[name]({ target: p, data }); } catch (e) { console.error(e); } };
    const setState = (s) => { if (s === state) return; state = s; fire('onStateChange', s); };
    const startAd = () => { adDone = true; inAd = { video, t }; video = AD_ID; t = 0; };
    const advance = () => {
      const now = performance.now();
      if (state === S.PLAYING) {
        t += ((now - last) / 1000) * rate;
        if (inAd && t >= AD.seconds) {
          video = inAd.video; t = inAd.t; inAd = null;
        } else if (AD && !adDone && !inAd && t >= AD.at) {
          startAd();
        } else if (dur() > 0 && t >= dur()) {
          t = dur(); setState(S.ENDED);
        }
      }
      last = now;
    };
    setInterval(advance, 50);
    const open = (v, start, play) => {
      if (v && typeof v === 'object') { start = v.startSeconds; v = v.videoId; }
      advance();
      inAd = null; adDone = false;
      video = v; t = Number(start) || 0;
      f.src = 'https://www.youtube.com/embed/' + v + '?enablejsapi=1';
      if (play && REFUSE != null) { setState(S.UNSTARTED); fire('onError', REFUSE); return; }
      setState(play ? S.PLAYING : S.CUED);
      if (play) advance();
    };
    const p = {
      cueVideoById: (v, s) => open(v, s, false),
      loadVideoById: (v, s) => open(v, s, true),
      playVideo: () => { advance(); if (!video) return; if (REFUSE != null) { fire('onError', REFUSE); return; } setState(S.PLAYING); advance(); },
      pauseVideo: () => { advance(); if (state === S.PLAYING || state === S.BUFFERING) setState(S.PAUSED); },
      stopVideo: () => { advance(); setState(S.CUED); },
      // YouTube ignores seeks during an ad.
      seekTo: (s) => { setTimeout(() => { advance(); if (inAd) return; const d = dur(); t = Math.max(0, d > 0 ? Math.min(d, Number(s)) : Number(s)); if (state === S.ENDED) setState(S.PAUSED); }, 120); },
      getCurrentTime: () => { advance(); return t; },
      getPlayerState: () => state,
      getDuration: () => (video ? dur() : 0),
      getVideoLoadedFraction: () => 1,
      getVideoData: () => ({ video_id: video, title: (inAd ? 'Fake ad for ' : 'Fake ') + video, author: 'Fake' }),
      getPlaylist: () => [],
      setPlaybackRate: (r) => { advance(); rate = Number(r) || 1; fire('onPlaybackRateChange', rate); },
      getPlaybackRate: () => rate,
      getAvailablePlaybackRates: () => [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2],
      mute: () => { muted = true; }, unMute: () => { muted = false; }, isMuted: () => muted,
      setVolume: () => {}, getVolume: () => 100,
      loadModule: () => {}, unloadModule: () => {},
      setSize: () => {}, getIframe: () => f, destroy: () => f.remove(),
    };
    p.__f = {
      get state() { return state; },
      get t() { return t; }, set t(v) { t = Number(v); },
      get video() { return video; }, set video(v) { video = v; },
      get inAd() { return inAd != null; },
      setState,
    };
    (window.__yt = window.__yt || []).push(p);
    const delay = (window.parent && window.parent.__readyDelay) || window.__readyDelay || 30;
    setTimeout(() => fire('onReady'), delay);
    return p;
  }
  window.YT = { Player, PlayerState: S, loaded: 1 };
  setTimeout(() => window.onYouTubeIframeAPIReady && window.onYouTubeIframeAPIReady(), 0);
})();`;
}

const EMBED = '<!doctype html><html><body style="margin:0;background:#111"></body></html>';

/// Serves the fake to every page of the Playwright [context]. Options:
/// `durations` (by id; the catalog's by default), `ad` ({seconds, at}, or parsed
/// from E2E_FAKE_AD by default), `refuse` (an error code, or parsed from
/// E2E_FAKE_REFUSE by default) and `embed` (the embed page's HTML: the framing matrix
/// passes the test card of qa/testcard.mjs).
export async function installFakeYoutube(context, { durations = catalogDurations(), ad = parseAd(process.env.E2E_FAKE_AD), refuse = parseRefuse(process.env.E2E_FAKE_REFUSE), embed = EMBED } = {}) {
  const body = fakeApi({ durations, ad, refuse });
  await context.route(/^https:\/\/www\.youtube\.com\/iframe_api/, (r) => r.fulfill({ contentType: 'text/javascript', body }));
  await context.route(/^https:\/\/www\.youtube(-nocookie)?\.com\/embed\//, (r) => r.fulfill({ contentType: 'text/html', body: embed }));
  // Thumbnails, avatars and anything else of YouTube's: never the network.
  await context.route(/^https:\/\/([a-z0-9-]+\.)?(ytimg|ggpht)\.com\//, (r) => r.fulfill({ status: 404, body: '' }));
  await context.route(/^https:\/\/www\.youtube(-nocookie)?\.com\/(?!iframe_api|embed\/)/, (r) => r.fulfill({ status: 404, body: '' }));
}
