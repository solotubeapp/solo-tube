import type { YtPlayer } from './session';

/** The bits of window.YT the app uses. */
export interface YtNamespace {
  Player: new (
    el: HTMLElement,
    opts: {
      videoId: string;
      host?: string;
      width?: string | number;
      height?: string | number;
      playerVars: Record<string, string | number>;
      events: {
        onReady?: (e: { target: YtPlayer }) => void;
        onStateChange?: (e: { data: number }) => void;
        onError?: (e: { data: number }) => void;
      };
    },
  ) => YtPlayer;
}

declare global {
  interface Window {
    YT?: YtNamespace;
    onYouTubeIframeAPIReady?: () => void;
  }
}

export const IFRAME_API = 'https://www.youtube.com/iframe_api';

let loading: Promise<YtNamespace> | null = null;

/** Loads YouTube's IFrame API once per page. Rejects if the script can't load (offline, blocked). */
export function loadYouTubeApi(doc: Document = document, win: Window = window): Promise<YtNamespace> {
  if (win.YT?.Player) return Promise.resolve(win.YT);
  if (loading) return loading;
  loading = new Promise<YtNamespace>((resolve, reject) => {
    const previous = win.onYouTubeIframeAPIReady;
    win.onYouTubeIframeAPIReady = () => {
      previous?.();
      resolve(win.YT!);
    };
    const s = doc.createElement('script');
    s.src = IFRAME_API;
    s.async = true;
    s.onerror = () => {
      loading = null;
      s.remove();
      reject(new Error('YouTube player could not load'));
    };
    doc.head.appendChild(s);
  });
  return loading;
}

/** Test hook. */
export function resetYouTubeApiForTests(): void {
  loading = null;
}

/**
 * Player parameters: no YouTube controls, captions, keyboard, annotations or related
 * videos from other channels; inline on iPhone; our own UI sits on top.
 */
export function playerVars(start: number, origin: string): Record<string, string | number> {
  return {
    controls: 0,
    disablekb: 1,
    fs: 0,
    rel: 0,
    iv_load_policy: 3,
    cc_load_policy: 0,
    playsinline: 1,
    modestbranding: 1,
    hl: 'en',
    origin,
    ...(start > 0 ? { start } : {}),
  };
}
