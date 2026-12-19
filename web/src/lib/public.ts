/**
 * Settings the browser code needs (inlined at build time from NEXT_PUBLIC_* variables).
 * Server-only settings stay in lib/catalog/config.ts.
 */
const trim = (v: string | undefined, fallback: string) => ((v ?? '').trim() || fallback).replace(/\/+$/, '');

export const PUBLIC = {
  /** The landing site: legal pages, store links, "about". */
  landingBase: trim(process.env.NEXT_PUBLIC_LANDING_BASE, 'https://solotube-landing.web.app'),
  /** This web app's canonical origin (share links). */
  siteBase: trim(process.env.NEXT_PUBLIC_SITE_BASE, 'https://solotube-web.web.app'),
  /** Go API; empty in the static preview. */
  apiBase: trim(process.env.NEXT_PUBLIC_API_BASE, ''),
} as const;

/** A page of the landing site. */
export const landingPage = (path: string) => `${PUBLIC.landingBase}${path.startsWith('/') ? '' : '/'}${path}`;
