import path from 'node:path';

/** Strips trailing slashes so paths can be appended with a leading "/". */
export function trimBase(url: string | undefined, fallback = ''): string {
  const v = (url ?? '').trim();
  return (v === '' ? fallback : v).replace(/\/+$/, '');
}

/** Public site settings. Read on the server (build time for static pages, request time for ISR). */
export const config = {
  /** Canonical origin of this site: https://watchsolotube.com once the domain is live. */
  siteBase: trimBase(process.env.SITE_BASE, 'https://solotube-preview.web.app'),
  /** The Flutter web app (interactive player). Links go to `${appBase}/watch/<id>`. */
  appBase: trimBase(process.env.APP_BASE, 'https://solotube-preview.web.app'),
  /** Go API origin. Empty = static fallback data (deploy/web-preview/data). */
  apiBase: trimBase(process.env.API_BASE),
  /** Store listings. Empty = "coming soon" badge. */
  appStoreUrl: (process.env.APP_STORE_URL ?? '').trim(),
  playStoreUrl: (process.env.PLAY_STORE_URL ?? '').trim(),
  supportEmail: (process.env.SUPPORT_EMAIL ?? '').trim() || 'support@watchsolotube.com',
  /** Directory with catalog.json and subs/ for the static fallback. */
  staticDataDir: process.env.STATIC_DATA_DIR ? path.resolve(process.env.STATIC_DATA_DIR) : path.resolve(process.cwd(), '../deploy/web-preview/data'),
  /** Seconds before a server-rendered catalog page is regenerated. */
  revalidateSeconds: 3600,
} as const;

export const SITE_NAME = 'Solo Tube';

export function absoluteUrl(pathname: string, base: string = config.siteBase): string {
  if (/^https?:\/\//.test(pathname)) return pathname;
  return `${trimBase(base)}${pathname.startsWith('/') ? '' : '/'}${pathname}`;
}

/** Deep link into the Flutter web app's player. */
export function watchUrl(videoId: string, base: string = config.appBase): string {
  return `${trimBase(base)}/watch/${encodeURIComponent(videoId)}`;
}

export function appChannelUrl(channelId: string, base: string = config.appBase): string {
  return `${trimBase(base)}/channel/${encodeURIComponent(channelId)}`;
}
