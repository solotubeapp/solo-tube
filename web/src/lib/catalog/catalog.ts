import { cache } from 'react';
import { createApiSource } from './api-source';
import { config } from './config';
import { createStaticSource } from './static-source';
import type { CatalogSource } from './types';

let source: CatalogSource | null = null;

/** The catalog: the Go API when API_BASE is set, else the static preview export. */
export function catalog(): CatalogSource {
  return (source ??= config.apiBase ? createApiSource(config.apiBase) : createStaticSource(config.staticDataDir));
}

// Per-request dedupe: generateMetadata and the page read the same objects.
export const getVideo = cache((id: string) => catalog().video(id));
export const getSubtitles = cache((id: string) => catalog().subtitles(id));
export const getChannel = cache((id: string) => catalog().channel(id));
export const getTopic = cache((slug: string) => catalog().topic(slug));
export const getTopics = cache(() => catalog().topics());
export const getFeatured = cache((limit: number) => catalog().featured(limit));
