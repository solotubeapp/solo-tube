import { toCues } from '@/lib/catalog/normalize';
import type { Cue } from '@/lib/catalog/types';
import { toSearchIndex, type SearchIndex } from '@/lib/search/search';
import { toDict, type Dict } from '@/lib/words/dict';
import { toExplains, type Explain } from '@/lib/words/explain';

/**
 * Browser-side loaders for the static data in public/data, each fetched once per page
 * load and shared by every screen that needs it. A failed load is forgotten so the next
 * call tries again.
 */

export async function fetchJson(url: string): Promise<unknown> {
  const r = await fetch(url);
  if (!r.ok) throw new Error(`${r.status}`);
  return r.json();
}

const cache = new Map<string, Promise<unknown>>();

function once<T>(key: string, load: () => Promise<T>): Promise<T> {
  let p = cache.get(key) as Promise<T> | undefined;
  if (!p) {
    p = load();
    cache.set(key, p);
    p.catch(() => cache.delete(key));
  }
  return p;
}

/** A video's dictionary slice; empty when it can't load. */
export const loadDict = (videoId: string): Promise<Dict> =>
  once(`dict:${videoId}`, async () => toDict(await fetchJson(`/data/dict/${videoId}.json`))).catch(() => toDict({}));

/** The whole dictionary (Words: saved words of any video, words added by hand). */
export const loadFullDict = (): Promise<Dict> => once('dict:all', async () => toDict(await fetchJson('/data/dict-all.json')));

/** AI explanations of a video's sentences, by cue `i`. */
export const loadExplains = (videoId: string): Promise<Map<number, Explain>> =>
  once(`explain:${videoId}`, async () => toExplains(await fetchJson(`/data/explain/${videoId}.json`)));

/** A video's subtitles (Clips cuts its lines from them). */
export const loadCues = (videoId: string): Promise<Cue[]> => once(`subs:${videoId}`, async () => toCues(await fetchJson(`/data/subs/${videoId}.json`)));

/** Search's index of every subtitle line. */
export const loadSearchIndex = (): Promise<SearchIndex> => once('search', async () => toSearchIndex(await fetchJson('/data/search.json')));

export function resetDataCacheForTests(): void {
  cache.clear();
}
