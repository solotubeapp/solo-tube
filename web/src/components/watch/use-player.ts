'use client';

import { useEffect, useRef, useState, useSyncExternalStore } from 'react';
import type { Cue } from '@/lib/catalog/types';
import { PlayerSession, type ClipRange, type PlayerSnapshot, type SessionHooks } from '@/lib/player/session';
import { loadYouTubeApi, playerVars } from '@/lib/player/youtube';
import { noSubscribe } from '@/lib/store/store';

export interface PlayerOptions {
  videoId: string;
  cues: readonly Cue[];
  duration: number;
  startAt: number;
  rate: number;
  autoPause: boolean;
  /** Clips: the part of the video to play. */
  clip?: ClipRange;
  hooks: SessionHooks;
}

/** The page has had a click, tap or key press (sticky user activation). */
const MAX_RELOADS = 2;

function hasUserActivation(): boolean {
  return navigator.userActivation?.hasBeenActive ?? false;
}

/** The page was reached inside the app (a click, Up next, autoplay), not loaded from its URL. */
function cameInApp(): boolean {
  const first = performance.getEntriesByType('navigation')[0]?.name ?? window.location.href;
  return first !== window.location.href;
}

const IDLE: PlayerSnapshot = new PlayerSession({
  videoId: '',
  cues: [],
  duration: 0,
}).get();

/**
 * Binds a PlayerSession to a YouTube IFrame player created inside `host`. A new session
 * (and player) is made per video and per retry; the old one is disposed, which saves its
 * progress. `failed` is set when YouTube's script can't load (offline, blocked).
 */
export function usePlayer(o: PlayerOptions) {
  // A callback ref, not a ref object: when the layout swaps the player's element (phone and
  // desktop layouts settle right after the page loads), the player is made again inside the
  // new one instead of staying in the element that left the page.
  const [box, host] = useState<HTMLDivElement | null>(null);
  const latest = useRef(o);
  useEffect(() => {
    latest.current = o;
  });
  const [session, setSession] = useState<PlayerSession | null>(null);
  const [failed, setFailed] = useState(false);
  const [attempt, setAttempt] = useState(0);
  // When the player is made again for the same video (the layout swapped its element, e.g. a
  // window resized past the phone width or an iPad turned), it carries on from the same moment,
  // playing if it was.
  const carry = useRef<{ videoId: string; t: number; playing: boolean } | null>(null);
  // YouTube sometimes stops sending a video (error 5 after a far seek on a slow network): the
  // player is made again from the same moment, twice at most per video, before an error shows.
  const reloads = useRef({ videoId: '', n: 0, resume: false });

  useEffect(() => {
    if (!box) return;
    const opts = latest.current;
    const kept = carry.current?.videoId === opts.videoId ? carry.current : null;
    carry.current = null;
    // A new video plays by itself once the learner has used the page (Up next, autoplay, a
    // click on a video), as on YouTube; browsers refuse sound before any interaction.
    // A page opened from its URL (typed, a link from outside, a reload) waits for Play.
    const autoplay = kept ? kept.playing : cameInApp() && hasUserActivation();
    const s = new PlayerSession({
      videoId: opts.videoId,
      cues: opts.cues,
      duration: opts.duration,
      startAt: kept ? kept.t : opts.startAt,
      rate: opts.rate,
      autoPause: opts.autoPause,
      clip: opts.clip,
      // Hooks read the latest callbacks, so the session never holds stale closures.
      hooks: {
        onProgress: (t, d) => latest.current.hooks.onProgress?.(t, d),
        onWatched: (sec) => latest.current.hooks.onWatched?.(sec),
        onEnded: () => latest.current.hooks.onEnded?.(),
        onLoadError: () => {
          const r = reloads.current;
          if (r.videoId !== opts.videoId) reloads.current = { videoId: opts.videoId, n: 0, resume: false };
          if (reloads.current.n >= MAX_RELOADS) return false;
          reloads.current.n++;
          reloads.current.resume = true;
          setAttempt((n) => n + 1);
          return true;
        },
      },
    });
    setSession(s);
    setFailed(false);
    // Closing or hiding the tab never unmounts the page: save the position then too.
    const save = () => {
      if (document.visibilityState === 'hidden') s.saveNow();
    };
    window.addEventListener('pagehide', s.saveNow);
    document.addEventListener('visibilitychange', save);
    let cancelled = false;
    let cleanupPlayer = () => {};
    loadYouTubeApi().then(
      (YT) => {
        if (cancelled) return;
        const el = document.createElement('div');
        box.appendChild(el);
        const player = new YT.Player(el, {
          videoId: opts.videoId,
          width: '100%',
          height: '100%',
          playerVars: playerVars(s.startSeconds, window.location.origin),
          events: {
            onReady: (e) => {
              if (cancelled) return e.target.destroy();
              // The page's own controls and shortcuts drive the video: YouTube's iframe is
              // not a Tab stop (it would take focus with no visible ring).
              box.querySelectorAll('iframe').forEach((f) => (f.tabIndex = -1));
              s.attach(e.target);
              if (autoplay) s.play();
            },
            onStateChange: (e) => s.onState(e.data),
            onError: (e) => s.onError(e.data),
          },
        });
        // Destroyed with the session once ready; before that, the effect cleanup does it.
        cleanupPlayer = () => {
          if (!s.get().ready) player.destroy();
        };
      },
      () => {
        if (!cancelled) setFailed(true);
      },
    );
    return () => {
      cancelled = true;
      const last = s.get();
      // Swapped again before this player was ready (two layout swaps in a row): keep what it carried.
      carry.current =
        !last.ready && kept ? kept : { videoId: opts.videoId, t: last.position, playing: last.playing || reloads.current.resume || last.loadError };
      reloads.current.resume = false;
      window.removeEventListener('pagehide', s.saveNow);
      document.removeEventListener('visibilitychange', save);
      cleanupPlayer();
      s.dispose();
      box.replaceChildren();
    };
  }, [o.videoId, attempt, box]);

  const snap = useSyncExternalStore(
    session?.subscribe ?? noSubscribe,
    () => session?.get() ?? IDLE,
    () => IDLE,
  );
  return { host, session, snap, failed, retry: () => setAttempt((n) => n + 1) };
}
