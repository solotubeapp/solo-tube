import type { VideoCard } from '@/lib/catalog/types';
import type { Library } from '@/lib/data/library';
import { fitOf, LEVELS, parseLevel, type Level } from '@/lib/level';
import { wordsIn, type SearchIndex } from '@/lib/search/search';
import type { Dict, DictEntry, VocabWord } from '@/lib/words/dict';

export type ChannelSort = 'latest' | 'level' | 'oldest';

/** The channel's videos in the library, newest first. */
export function channelVideos(lib: Library, channelId: string): VideoCard[] {
  return lib.videos.filter((v) => v.channel.id === channelId).sort((a, b) => b.publishedAt.localeCompare(a.publishedAt));
}

/** The channel's usual level: its most common CEFR, the harder one on a tie. */
export function channelCefr(videos: readonly VideoCard[]): string {
  const n = new Map<string, number>();
  for (const v of videos) if (parseLevel(v.cefr)) n.set(v.cefr, (n.get(v.cefr) ?? 0) + 1);
  const rank = (c: string) => LEVELS.indexOf(parseLevel(c)!);
  return [...n].sort((a, b) => b[1] - a[1] || rank(b[0]) - rank(a[0]))[0]?.[0] ?? '';
}

export function sortVideos(videos: readonly VideoCard[], sort: ChannelSort, level: Level): VideoCard[] {
  if (sort === 'latest') return [...videos];
  if (sort === 'oldest') return [...videos].reverse();
  const order = { fit: 0, stretch: 1, easy: 2, hard: 3 } as const;
  return [...videos].sort((a, b) => order[fitOf(a.cefr, level)] - order[fitOf(b.cefr, level)]);
}

export interface ChannelWord extends VocabWord {
  entry: DictEntry;
  /** A video of the channel that says it. */
  videoId: string;
}

/** The channel's vocabulary across its videos, most used first. */
export function mergeVocab(dicts: readonly { videoId: string; dict: Dict }[]): ChannelWord[] {
  const out = new Map<string, ChannelWord>();
  for (const { videoId, dict } of dicts) {
    for (const v of dict.vocab) {
      const had = out.get(v.lemma);
      if (had) had.n += v.n;
      else out.set(v.lemma, { ...v, entry: dict.entries[v.lemma]!, videoId });
    }
  }
  return [...out.values()].sort((a, b) => b.n - a.n);
}

/** The first subtitle line of a video that says the word (any form), for a saved word's context. */
export function firstLine(index: SearchIndex | null, videoId: string, lemma: string): { s: number; en: string; vi: string } | null {
  const cues = index?.videos.find((v) => v.id === videoId)?.cues ?? [];
  const key = (w: string) => index!.forms[w] ?? w;
  const c = cues.find((c) => wordsIn(c.en).some((w) => key(w.key) === lemma));
  return c ? { s: c.s, en: c.en, vi: c.vi } : null;
}
