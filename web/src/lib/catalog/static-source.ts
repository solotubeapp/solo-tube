import { readFile } from 'node:fs/promises';
import path from 'node:path';
import { config } from './config';
import { CHANNEL_ID, TOPIC_SLUG, VIDEO_ID, toCard, toCues } from './normalize';
import { TOPICS, topicBySlug } from './topics';
import type { CatalogSource, Channel, ChannelPage, SitemapData, VideoCard, VideoDetail } from './types';
import { interleaveByChannel } from './catalog-utils';

// The static fallback reads the web-preview export (deploy/web-preview/data): the same
// catalog the Flutter web preview uses without a backend.

interface RawVideo {
  id: string;
  description?: string;
  popularity?: number;
  channel?: { id?: string; title?: string; thumbnail_url?: string };
  [k: string]: unknown;
}

interface Loaded {
  raw: RawVideo[];
  cards: VideoCard[];
  exportedAt: string;
}

export function createStaticSource(dir: string = config.staticDataDir): CatalogSource {
  let loading: Promise<Loaded> | null = null;
  const load = () =>
    (loading ??= readFile(path.join(dir, 'catalog.json'), 'utf8').then((text) => {
      const json = JSON.parse(text) as { exported_at?: string; videos?: RawVideo[] };
      const raw = (json.videos ?? []).filter((v) => VIDEO_ID.test(String(v.id)));
      raw.sort((a, b) => (b.popularity ?? 0) - (a.popularity ?? 0));
      const cards = raw.map(toCard).filter((c): c is VideoCard => c !== null);
      return { raw, cards, exportedAt: json.exported_at ?? new Date(0).toISOString() };
    }));

  const channelOf = (cards: VideoCard[], id: string): Channel | null => {
    const mine = cards.filter((c) => c.channel.id === id);
    const first = mine[0];
    if (!first) return null;
    const weights = new Map<number, number>();
    for (const c of mine) c.topicIds.forEach((t, i) => weights.set(t, (weights.get(t) ?? 0) + 1 / (i + 1)));
    const top = [...weights.entries()].sort((a, b) => b[1] - a[1] || a[0] - b[0])[0];
    return {
      id,
      title: first.channel.title,
      handle: null,
      thumbnailUrl: first.channel.thumbnailUrl,
      description: '',
      videoCount: mine.length,
      levelMin: Math.min(...mine.map((c) => c.level)),
      levelMax: Math.max(...mine.map((c) => c.level)),
      topicId: top ? top[0] : null,
    };
  };

  return {
    kind: 'static',
    async video(id) {
      if (!VIDEO_ID.test(id)) return null;
      const { raw, cards } = await load();
      const card = cards.find((c) => c.id === id);
      if (!card) return null;
      const r = raw.find((v) => v.id === id);
      return { ...card, description: typeof r?.description === 'string' ? r.description : '' } satisfies VideoDetail;
    },
    async subtitles(id) {
      if (!VIDEO_ID.test(id)) return [];
      try {
        return toCues(JSON.parse(await readFile(path.join(dir, 'subs', `${id}.vi.json`), 'utf8')));
      } catch {
        return [];
      }
    },
    async channel(id): Promise<ChannelPage | null> {
      if (!CHANNEL_ID.test(id)) return null;
      const { cards } = await load();
      const channel = channelOf(cards, id);
      if (!channel) return null;
      const videos = cards.filter((c) => c.channel.id === id).sort((a, b) => b.publishedAt.localeCompare(a.publishedAt));
      return { channel, videos };
    },
    async topic(slug) {
      if (!TOPIC_SLUG.test(slug)) return null;
      const topic = topicBySlug(slug);
      if (!topic) return null;
      const { cards } = await load();
      return { topic, videos: cards.filter((c) => c.topicIds.includes(topic.id)) };
    },
    async topics() {
      return [...TOPICS];
    },
    async featured(limit) {
      const { cards } = await load();
      return interleaveByChannel(cards).slice(0, limit);
    },
    async sitemap(): Promise<SitemapData> {
      const { cards, exportedAt } = await load();
      const channels = new Map<string, string>();
      for (const c of cards) if (!channels.has(c.channel.id)) channels.set(c.channel.id, exportedAt);
      return {
        videos: cards.map((c) => ({ id: c.id, channelId: c.channel.id, updatedAt: exportedAt })),
        channels: [...channels].map(([id, updatedAt]) => ({ id, updatedAt })),
        topics: TOPICS.map((t) => t.slug),
      };
    },
  };
}
