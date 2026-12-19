import type { Clip } from '@/lib/catalog/clips';
import { TOPICS } from '@/lib/catalog/topics';
import type { VideoCard } from '@/lib/catalog/types';
import { fitOf, type Level } from '@/lib/level';

export type HomeChip = { kind: 'all' } | { kind: 'level' } | { kind: 'following' } | { kind: 'topic'; slug: string } | { kind: 'short' } | { kind: 'recent' };

/** Chips over the feed: All, At your level, Following, the topics that have videos, Under 10 min, Recently added. */
export function homeChips(videos: readonly VideoCard[]): HomeChip[] {
  const used = new Set(videos.flatMap((v) => v.topicIds));
  return [
    { kind: 'all' },
    { kind: 'level' },
    { kind: 'following' },
    ...TOPICS.filter((t) => used.has(t.id)).map((t) => ({ kind: 'topic' as const, slug: t.slug })),
    { kind: 'short' },
    { kind: 'recent' },
  ];
}

export const chipKey = (c: HomeChip) => (c.kind === 'topic' ? `topic:${c.slug}` : c.kind);

/** The videos a chip shows. */
export function filterVideos(videos: readonly VideoCard[], chip: HomeChip, o: { level: Level; follows: readonly string[] }): VideoCard[] {
  switch (chip.kind) {
    case 'all':
      return [...videos];
    case 'level':
      return videos.filter((v) => fitOf(v.cefr, o.level) === 'fit' || fitOf(v.cefr, o.level) === 'stretch');
    case 'following':
      return videos.filter((v) => o.follows.includes(v.channel.id));
    case 'topic': {
      const id = TOPICS.find((t) => t.slug === chip.slug)?.id;
      return videos.filter((v) => id !== undefined && v.topicIds.includes(id));
    }
    case 'short':
      return videos.filter((v) => v.durationSec < 600);
    case 'recent':
      return [...videos].sort((a, b) => b.publishedAt.localeCompare(a.publishedAt));
  }
}

const FIT_ORDER = { fit: 0, stretch: 1, easy: 2, hard: 3 } as const;

/** Recommended: at your level first, then a little challenge, easy, hard; unwatched before watched. */
export function recommended(videos: readonly VideoCard[], level: Level, watched: ReadonlySet<string>): VideoCard[] {
  return [...videos].sort((a, b) => Number(watched.has(a.id)) - Number(watched.has(b.id)) || FIT_ORDER[fitOf(a.cefr, level)] - FIT_ORDER[fitOf(b.cefr, level)]);
}

/** Clips for the Home shelf: one per video first, so the shelf is varied. */
export function clipShelf(clips: readonly Clip[], n: number): Clip[] {
  const firsts: Clip[] = [];
  const rest: Clip[] = [];
  const seen = new Set<string>();
  for (const c of clips) {
    if (seen.has(c.videoId)) rest.push(c);
    else {
      seen.add(c.videoId);
      firsts.push(c);
    }
  }
  return [...firsts, ...rest].slice(0, n);
}
