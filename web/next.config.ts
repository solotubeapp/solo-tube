import type { NextConfig } from 'next';

const apiBase = (process.env.API_BASE ?? '').replace(/\/+$/, '');

const securityHeaders = [
  { key: 'X-Content-Type-Options', value: 'nosniff' },
  { key: 'Referrer-Policy', value: 'strict-origin-when-cross-origin' },
  { key: 'X-Frame-Options', value: 'SAMEORIGIN' },
  { key: 'Permissions-Policy', value: 'camera=(), microphone=(), geolocation=(), interest-cohort=()' },
  { key: 'Strict-Transport-Security', value: 'max-age=31536000; includeSubDomains' },
];

const nextConfig: NextConfig = {
  output: 'standalone',
  poweredByHeader: false,
  reactStrictMode: true,
  turbopack: { root: import.meta.dirname },
  // OG images read the Inter subsets at runtime; make sure standalone output ships them.
  outputFileTracingIncludes: { '/**': ['./src/assets/fonts/**'] },
  outputFileTracingRoot: import.meta.dirname,
  experimental: {
    // Two root layouts (English at /, Vietnamese at /vi) need a global 404 page.
    globalNotFound: true,
  },
  async headers() {
    return [
      { source: '/:path*', headers: securityHeaders },
      { source: '/demo/:file*', headers: [{ key: 'Cache-Control', value: 'public, max-age=604800, immutable' }] },
    ];
  },
  async rewrites() {
    if (!apiBase) return [];
    // Invite / share links and the app-link files are served by the Go API (backend
    // landing.go). Once the site owns the domain these paths must keep working.
    return [
      { source: '/i/:code', destination: `${apiBase}/i/:code` },
      { source: '/s/:id', destination: `${apiBase}/s/:id` },
      { source: '/.well-known/apple-app-site-association', destination: `${apiBase}/.well-known/apple-app-site-association` },
      { source: '/.well-known/assetlinks.json', destination: `${apiBase}/.well-known/assetlinks.json` },
    ];
  },
};

export default nextConfig;
