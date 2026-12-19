import type { NextConfig } from 'next';

// The landing site is fully static (Firebase Hosting / any CDN): `next build` writes
// out/. Security headers live in the host config (deploy/websites/firebase.json).
const nextConfig: NextConfig = {
  output: 'export',
  trailingSlash: false,
  poweredByHeader: false,
  reactStrictMode: true,
  images: { unoptimized: true },
  transpilePackages: ['@solotube/ui'],
  turbopack: { root: import.meta.dirname + '/..' },
  outputFileTracingRoot: import.meta.dirname + '/..',
  experimental: {
    // Two root layouts (English at /, Vietnamese at /vi) need a global 404 page.
    globalNotFound: true,
  },
};

export default nextConfig;
