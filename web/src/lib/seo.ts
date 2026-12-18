import type { MetadataRoute } from 'next';
import { absoluteUrl, config, SITE_NAME, watchUrl } from './config';
import { cefrBand, formatMinutes, isoDuration, truncate } from './format';
import type { Cue, SitemapData, Topic, VideoCard, VideoDetail } from './types';

export interface TranscriptLine {
  s: number;
  en: string;
  vi: string;
}

/**
 * Joins subtitle fragments into readable sentences (cues are short, timed pieces).
 * A line ends at sentence punctuation or when it would pass maxChars.
 */
export function groupSentences(cues: readonly Cue[], maxChars = 140): TranscriptLine[] {
  const out: TranscriptLine[] = [];
  let cur: TranscriptLine | null = null;
  for (const c of cues) {
    const en = c.en.trim();
    if (!en) continue;
    const vi = c.vi.trim();
    if (cur && cur.en.length + en.length + 1 > maxChars) {
      out.push(cur);
      cur = null;
    }
    cur = cur ? { s: cur.s, en: `${cur.en} ${en}`, vi: [cur.vi, vi].filter(Boolean).join(' ') } : { s: c.s, en, vi };
    if (/[.!?…]["')\]]?$/.test(en)) {
      out.push(cur);
      cur = null;
    }
  }
  if (cur) out.push(cur);
  return out;
}

/** The first `count` bilingual lines of a transcript (lines without a translation are skipped). */
export function transcriptExcerpt(cues: readonly Cue[], count = 10): TranscriptLine[] {
  return groupSentences(cues)
    .filter((l) => l.vi !== '')
    .slice(0, count);
}

export function videoPageTitle(v: VideoCard): string {
  return `${v.title} – learn English with bilingual subtitles`;
}

export function videoPageDescription(v: VideoCard, topics: readonly Topic[] = []): string {
  const band = cefrBand(v.cefr);
  const facts = [band && `${band} level`, formatMinutes(v.durationSec)].filter(Boolean).join(', ');
  const topicText = topics.length ? ` Topics: ${topics.map((t) => t.name).join(', ')}.` : '';
  return truncate(
    `Learn English with “${v.title}” by ${v.channel.title} (${facts}). ` +
      `English and Vietnamese subtitles; tap any word for its meaning and pronunciation.${topicText}`,
    300,
  );
}

/** Escapes a JSON-LD payload for a <script> tag (no "</script>" or HTML comment breakouts). */
export function jsonLd(data: unknown): string {
  return JSON.stringify(data).replace(/</g, '\\u003c').replace(/>/g, '\\u003e').replace(/&/g, '\\u0026');
}

/** schema.org VideoObject: the YouTube video, embeddable via youtube-nocookie. */
export function videoJsonLd(v: VideoDetail, opts: { transcript?: readonly TranscriptLine[]; base?: string } = {}) {
  const base = opts.base ?? config.siteBase;
  const transcript = opts.transcript?.map((l) => l.en).join(' ');
  return {
    '@context': 'https://schema.org',
    '@type': 'VideoObject',
    name: v.title,
    description: videoPageDescription(v),
    thumbnailUrl: v.thumbnailUrl ? [v.thumbnailUrl] : [`https://i.ytimg.com/vi/${v.id}/hqdefault.jpg`],
    ...(v.publishedAt ? { uploadDate: v.publishedAt } : {}),
    duration: isoDuration(v.durationSec),
    embedUrl: `https://www.youtube-nocookie.com/embed/${v.id}`,
    url: absoluteUrl(`/videos/${v.id}`, base),
    inLanguage: 'en',
    ...(transcript ? { transcript } : {}),
    author: { '@type': 'Person', name: v.channel.title, url: `https://www.youtube.com/channel/${v.channel.id}` },
    educationalLevel: v.cefr || undefined,
    potentialAction: { '@type': 'WatchAction', target: watchUrl(v.id) },
  };
}

export function breadcrumbJsonLd(items: readonly { name: string; path: string }[], base: string = config.siteBase) {
  return {
    '@context': 'https://schema.org',
    '@type': 'BreadcrumbList',
    itemListElement: items.map((it, i) => ({ '@type': 'ListItem', position: i + 1, name: it.name, item: absoluteUrl(it.path, base) })),
  };
}

export function itemListJsonLd(name: string, videos: readonly VideoCard[], base: string = config.siteBase) {
  return {
    '@context': 'https://schema.org',
    '@type': 'ItemList',
    name,
    itemListElement: videos.map((v, i) => ({ '@type': 'ListItem', position: i + 1, url: absoluteUrl(`/videos/${v.id}`, base), name: v.title })),
  };
}

export function organizationJsonLd(base: string = config.siteBase) {
  return {
    '@context': 'https://schema.org',
    '@graph': [
      { '@type': 'Organization', name: SITE_NAME, url: base, logo: absoluteUrl('/logo.png', base) },
      { '@type': 'WebSite', name: SITE_NAME, url: base, inLanguage: ['en', 'vi'] },
      {
        '@type': 'SoftwareApplication',
        name: SITE_NAME,
        applicationCategory: 'EducationalApplication',
        operatingSystem: 'iOS, Android, Web',
        offers: [
          { '@type': 'Offer', price: '0', priceCurrency: 'VND', name: 'Free' },
          { '@type': 'Offer', price: '399000', priceCurrency: 'VND', name: 'Premium 6 months' },
          { '@type': 'Offer', price: '599000', priceCurrency: 'VND', name: 'Premium 12 months' },
        ],
      },
    ],
  };
}

/** Static pages first, then catalog pages, newest content first. */
export const STATIC_PAGES: readonly { path: string; priority: number; freq: 'weekly' | 'monthly' | 'yearly' }[] = [
  { path: '/', priority: 1, freq: 'weekly' },
  { path: '/vi', priority: 0.9, freq: 'weekly' },
  { path: '/support', priority: 0.4, freq: 'monthly' },
  { path: '/privacy', priority: 0.3, freq: 'yearly' },
  { path: '/terms', priority: 0.3, freq: 'yearly' },
  { path: '/delete-account', priority: 0.3, freq: 'yearly' },
];

export function buildSitemap(data: SitemapData, base: string = config.siteBase, now: Date = new Date()): MetadataRoute.Sitemap {
  const date = (iso: string) => {
    const d = new Date(iso);
    return Number.isNaN(d.getTime()) || d.getTime() <= 0 ? now : d;
  };
  return [
    ...STATIC_PAGES.map((p) => ({
      url: absoluteUrl(p.path, base),
      lastModified: now,
      changeFrequency: p.freq,
      priority: p.priority,
      ...(p.path === '/' || p.path === '/vi' ? { alternates: { languages: { en: absoluteUrl('/', base), vi: absoluteUrl('/vi', base) } } } : {}),
    })),
    ...data.topics.map((slug) => ({ url: absoluteUrl(`/topics/${slug}`, base), lastModified: now, changeFrequency: 'daily' as const, priority: 0.6 })),
    ...data.channels.map((c) => ({
      url: absoluteUrl(`/channels/${c.id}`, base),
      lastModified: date(c.updatedAt),
      changeFrequency: 'weekly' as const,
      priority: 0.6,
    })),
    ...data.videos.map((v) => ({
      url: absoluteUrl(`/videos/${v.id}`, base),
      lastModified: date(v.updatedAt),
      changeFrequency: 'monthly' as const,
      priority: 0.7,
    })),
  ];
}
