// A stand-in for YouTube's IFrame API, for checking the gate scripts and the app's
// player logic where YouTube can't be reached or played (Linux containers, CI on
// Linux). Enabled with E2E_FAKE_YOUTUBE=1. It serves `iframe_api` and the embed
// page; its YT.Player keeps a clock that runs while "playing" (at the set rate),
// applies seeks after a short delay like the real player, fires the same events, and
// replaces the player's element with an iframe of the same id, as YouTube does.
// It shows no YouTube UI, so the "no YouTube UI visible" checks pass trivially with
// it: those need the real player (the macOS WebKit gate job).

export const API = `(() => {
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
    const duration = 4 * 3600; // longer than any video in the snapshot
    const fire = (name, data) => { try { ev[name] && ev[name]({ target: p, data }); } catch (e) { console.error(e); } };
    const setState = (s) => { if (s === state) return; state = s; fire('onStateChange', s); };
    const advance = () => {
      const now = performance.now();
      if (state === S.PLAYING) {
        t += ((now - last) / 1000) * rate;
        if (t >= duration) { t = duration; setState(S.ENDED); }
      }
      last = now;
    };
    setInterval(advance, 50);
    const open = (v, start, play) => {
      if (v && typeof v === 'object') { start = v.startSeconds; v = v.videoId; }
      advance();
      video = v; t = Number(start) || 0;
      f.src = 'https://www.youtube.com/embed/' + v + '?enablejsapi=1';
      setState(play ? S.PLAYING : S.CUED);
    };
    const p = {
      cueVideoById: (v, s) => open(v, s, false),
      loadVideoById: (v, s) => open(v, s, true),
      playVideo: () => { advance(); if (video) setState(S.PLAYING); },
      pauseVideo: () => { advance(); if (state === S.PLAYING || state === S.BUFFERING) setState(S.PAUSED); },
      stopVideo: () => { advance(); setState(S.CUED); },
      seekTo: (s) => { setTimeout(() => { advance(); t = Math.max(0, Math.min(duration, Number(s))); if (state === S.ENDED) setState(S.PAUSED); }, 120); },
      getCurrentTime: () => { advance(); return t; },
      getPlayerState: () => state,
      getDuration: () => duration,
      getVideoLoadedFraction: () => 1,
      getVideoData: () => ({ video_id: video, title: 'Fake ' + video, author: 'Fake' }),
      getPlaylist: () => [],
      setPlaybackRate: (r) => { advance(); rate = Number(r) || 1; fire('onPlaybackRateChange', rate); },
      getPlaybackRate: () => rate,
      getAvailablePlaybackRates: () => [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2],
      mute: () => { muted = true; }, unMute: () => { muted = false; }, isMuted: () => muted,
      setVolume: () => {}, getVolume: () => 100,
      loadModule: () => {}, unloadModule: () => {},
      setSize: () => {}, getIframe: () => f, destroy: () => f.remove(),
    };
    setTimeout(() => fire('onReady'), 30);
    return p;
  }
  window.YT = { Player, PlayerState: S, loaded: 1 };
  setTimeout(() => window.onYouTubeIframeAPIReady && window.onYouTubeIframeAPIReady(), 0);
})();`;

const EMBED = '<!doctype html><html><body style="margin:0;background:#111"></body></html>';

export async function installFakeYoutube(context) {
  await context.route(/^https:\/\/www\.youtube\.com\/iframe_api/, (r) => r.fulfill({ contentType: 'text/javascript', body: API }));
  await context.route(/^https:\/\/www\.youtube(-nocookie)?\.com\/embed\//, (r) => r.fulfill({ contentType: 'text/html', body: EMBED }));
  await context.route(/^https:\/\/i\.ytimg\.com\//, (r) => r.fulfill({ status: 404, body: '' }));
}
