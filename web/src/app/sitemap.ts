import type { MetadataRoute } from 'next';
import { catalog } from '@/lib/catalog';
import { buildSitemap } from '@/lib/seo';

export const revalidate = 3600;

export default async function sitemap(): Promise<MetadataRoute.Sitemap> {
  return buildSitemap(await catalog().sitemap());
}
