import type { NextConfig } from 'next';

// Preview (no API_BASE): a static export (out/) on Firebase Hosting, every video page
// pre-rendered from deploy/web-preview/data. With the API it runs as a Node server
// (WEB_OUTPUT=standalone) so new videos get pages without a rebuild.
const standalone = process.env.WEB_OUTPUT === 'standalone';

const nextConfig: NextConfig = {
  output: standalone ? 'standalone' : 'export',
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
