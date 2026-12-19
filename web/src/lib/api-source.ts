import { config } from './config';
import { CHANNEL_ID, TOPIC_SLUG, VIDEO_ID, toCards, toChannel, toCues, toDetail } from './normalize';
import { interleaveByChannel, uniqueById } from './catalog-utils';
import type { CatalogSource, ChannelPage, SitemapData, Topic, TopicPage } from './types';

// Reads the Go API's public catalog (backend/internal/httpapi/seo.go). Responses are
// cached by Next's data cache for `revalidateSeconds`; a failed refresh keeps serving
// the last good page.

export class ApiError extends Error {
  constructor(
    readonly status: number,
    readonly path: string,
  ) {
    super(`API ${path} answered ${status}`);
  }
}

type Fetch = typeof fetch;

export function createApiSource(base: string = config.apiBase, fetchImpl: Fetch = fetch): CatalogSource {
  const get = async (path: string, revalidate: number = config.revalidateSeconds): Promise<unknown | null> => {
    const res = await fetchImpl(`${base}${path}`, {
      headers: { Accept: 'application/json' },
      signal: AbortSignal.timeout(8000),
      next: { revalidate },
    } as RequestInit);
    if (res.status === 404 || res.status === 400) return null;
    if (!res.ok) throw new ApiError(res.status, path);
    return res.json();
  };
  const obj = (v: unknown): Record<string, unknown> => (typeof v === 'object' && v !== null ? (v as Record<string, unknown>) : {});

  const topics = async (): Promise<Topic[]> => {
    const raw = obj(await get('/v1/topics', 86400)).topics;
    return Array.isArray(raw)
      ? raw
          .map(obj)
          .filter((t) => typeof t.id === 'number' && typeof t.slug === 'string')
          .map((t) => ({ id: t.id as number, slug: t.slug as string, name: String(t.name ?? t.slug) }))
      : [];
  };

  const topic = async (slug: string): Promise<TopicPage | null> => {
    if (!TOPIC_SLUG.test(slug)) return null;
    const raw = await get(`/v1/public/topics/${slug}`);
    if (!raw) return null;
    const t = obj(obj(raw).topic);
    if (typeof t.id !== 'number') return null;
    return { topic: { id: t.id, slug: String(t.slug), name: String(t.name) }, videos: toCards(obj(raw).videos) };
  };

  return {
    kind: 'api',
    async video(id) {
      if (!VIDEO_ID.test(id)) return null;
      const raw = await get(`/v1/public/videos/${id}`);
      return raw ? toDetail(obj(raw).video) : null;
    },
    async subtitles(id) {
      if (!VIDEO_ID.test(id)) return [];
      const raw = await get(`/v1/videos/${id}/subtitles?lang=vi`);
      return raw ? toCues(raw) : [];
    },
    async channel(id): Promise<ChannelPage | null> {
      if (!CHANNEL_ID.test(id)) return null;
      const raw = await get(`/v1/public/channels/${id}`);
      const channel = raw ? toChannel(obj(raw).channel) : null;
      return channel ? { channel, videos: toCards(obj(raw).videos) } : null;
    },
    topic,
    topics,
    async featured(limit) {
      // The first few topics' most popular videos, mixed so channels alternate.
      const list = (await topics()).slice(0, 4);
      const pages = await Promise.all(list.map((t) => topic(t.slug).catch(() => null)));
      const merged: TopicPage['videos'] = [];
      const cols = pages.map((p) => p?.videos ?? []);
      for (let i = 0; cols.some((c) => i < c.length); i++) for (const c of cols) if (c[i]) merged.push(c[i]!);
      return interleaveByChannel(uniqueById(merged)).slice(0, limit);
    },
    async sitemap(): Promise<SitemapData> {
      const raw = obj(await get('/v1/public/sitemap'));
      const arr = (v: unknown) => (Array.isArray(v) ? v.map(obj) : []);
      return {
        videos: arr(raw.videos)
          .filter((v) => VIDEO_ID.test(String(v.id)))
          .map((v) => ({ id: String(v.id), channelId: String(v.channel_id), updatedAt: String(v.updated_at) })),
        channels: arr(raw.channels)
          .filter((c) => CHANNEL_ID.test(String(c.id)))
          .map((c) => ({ id: String(c.id), updatedAt: String(c.updated_at) })),
        topics: Array.isArray(raw.topics) ? raw.topics.filter((t): t is string => typeof t === 'string' && TOPIC_SLUG.test(t)) : [],
      };
    },
  };
}
