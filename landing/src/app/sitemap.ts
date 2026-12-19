import type { MetadataRoute } from 'next';
import { absoluteUrl } from '@/lib/config';

export const dynamic = 'force-static';

/** The landing site's pages. The web app publishes its own sitemap for videos and channels. */
export default function sitemap(): MetadataRoute.Sitemap {
  const page = (path: string, priority: number, alternates?: Record<string, string>): MetadataRoute.Sitemap[number] => ({
    url: absoluteUrl(path),
    changeFrequency: path === '/' || path === '/vi' ? 'weekly' : 'yearly',
    priority,
    ...(alternates ? { alternates: { languages: Object.fromEntries(Object.entries(alternates).map(([k, v]) => [k, absoluteUrl(v)])) } } : {}),
  });
  const langs = { en: '/', vi: '/vi' };
  return [
    page('/', 1, langs),
    page('/vi', 1, langs),
    page('/support', 0.5),
    page('/privacy', 0.3),
    page('/terms', 0.3),
    page('/delete-account', 0.3),
  ];
}
