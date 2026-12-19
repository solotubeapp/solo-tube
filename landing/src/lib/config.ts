import path from 'node:path';

/** Strips trailing slashes so paths can be appended with a leading "/". */
export function trimBase(url: string | undefined, fallback = ''): string {
  const v = (url ?? '').trim();
  return (v === '' ? fallback : v).replace(/\/+$/, '');
}

/**
 * Landing site settings, read at build time (the site is a static export). The landing
 * site and the web app are separate sites: every "Open Solo Tube" goes to appBase.
 */
export const config = {
  /** Canonical origin of this site. */
  siteBase: trimBase(process.env.SITE_BASE, 'https://solotube-landing.web.app'),
  /** The Solo Tube web app (watching and learning). */
  appBase: trimBase(process.env.APP_BASE, 'https://solotube-web.web.app'),
  /** Go API origin for the launch-notify form. Empty = preview (nothing is sent). */
  apiBase: trimBase(process.env.API_BASE),
  /** Store listings. Empty = "coming soon" badge. */
  appStoreUrl: (process.env.APP_STORE_URL ?? '').trim(),
  playStoreUrl: (process.env.PLAY_STORE_URL ?? '').trim(),
  supportEmail: (process.env.SUPPORT_EMAIL ?? '').trim() || 'support@watchsolotube.com',
  /** Library export used for "The library today" numbers. */
  staticDataDir: process.env.STATIC_DATA_DIR ? path.resolve(process.env.STATIC_DATA_DIR) : path.resolve(process.cwd(), '../deploy/web-preview/data'),
} as const;

export const SITE_NAME = 'Solo Tube';

export function absoluteUrl(pathname: string, base: string = config.siteBase): string {
  if (/^https?:\/\//.test(pathname)) return pathname;
  return `${trimBase(base)}${pathname.startsWith('/') ? '' : '/'}${pathname}`;
}
