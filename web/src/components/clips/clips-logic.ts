import type { Clip } from '@/lib/catalog/clips';
import { TOPICS } from '@/lib/catalog/topics';
import type { Cue, VideoCard } from '@/lib/catalog/types';
import type { Library } from '@/lib/data/library';
import { fitOf, type Level } from '@/lib/level';
import { lemmaOf, type Dict } from '@/lib/words/dict';
import { tokenize } from '@/lib/words/tokenize';
import { newWordsFor } from '@/components/watch/watch-logic';

/** The chips over Clips: For you, At your level, Following, one channel (from a link), the topics. */
export type ClipChip = { kind: 'forYou' } | { kind: 'level' } | { kind: 'following' } | { kind: 'channel'; id: string } | { kind: 'topic'; slug: string };

export const clipChipKey = (c: ClipChip): string => (c.kind === 'topic' ? `topic:${c.slug}` : c.kind === 'channel' ? `channel:${c.id}` : c.kind);

export function clipChips(lib: Library, channel: string | null): ClipChip[] {
  const videos = new Map(lib.videos.map((v) => [v.id, v]));
  const used = new Set(lib.clips.flatMap((c) => videos.get(c.videoId)!.topicIds));
  return [
    { kind: 'forYou' },
    { kind: 'level' },
    { kind: 'following' },
    ...(channel && lib.channels.some((c) => c.id === channel) ? [{ kind: 'channel' as const, id: channel }] : []),
    ...TOPICS.filter((t) => used.has(t.id)).map((t) => ({ kind: 'topic' as const, slug: t.slug })),
  ];
}

/** The chip a `?chip=` / `?channel=` link asks for; For you when it names nothing we have. */
export function chipFrom(chips: readonly ClipChip[], chip: string | null, channel: string | null): ClipChip {
  const want = channel ? `channel:${channel}` : chip;
  return chips.find((c) => clipChipKey(c) === want) ?? chips[0]!;
}

const FIT_ORDER = { fit: 0, stretch: 1, easy: 2, hard: 3 } as const;

/** One clip per video in turn (A1 B1 C1 A2 B2 …), so a run of clips isn't all from one video. */
export function interleave(clips: readonly Clip[]): Clip[] {
  const byVideo = new Map<string, Clip[]>();
  for (const c of clips) byVideo.set(c.videoId, [...(byVideo.get(c.videoId) ?? []), c]);
  const lists = [...byVideo.values()];
  const out: Clip[] = [];
  for (let i = 0; out.length < clips.length; i++) {
    for (const l of lists) {
      const c = l[i];
      if (c) out.push(c);
    }
  }
  return out;
}

/**
 * The clips a chip plays, in order. For you: at your level first, then a little
 * challenge, easy, hard, mixed across videos; clips seen this visit go last.
 */
export function clipQueue(lib: Library, chip: ClipChip, o: { level: Level; follows: readonly string[]; seen?: ReadonlySet<string> }): Clip[] {
  const videos = new Map(lib.videos.map((v) => [v.id, v]));
  const video = (c: Clip) => videos.get(c.videoId)!;
  const fit = (c: Clip) => fitOf(c.cefr || video(c).cefr, o.level);
  let list: Clip[];
  switch (chip.kind) {
    case 'forYou':
      list = interleave(lib.clips);
      break;
    case 'level':
      list = interleave(lib.clips.filter((c) => fit(c) === 'fit' || fit(c) === 'stretch'));
      break;
    case 'following':
      list = interleave(lib.clips.filter((c) => o.follows.includes(video(c).channel.id)));
      break;
    case 'channel':
      list = lib.clips.filter((c) => video(c).channel.id === chip.id);
      break;
    case 'topic': {
      const id = TOPICS.find((t) => t.slug === chip.slug)?.id;
      list = interleave(lib.clips.filter((c) => id !== undefined && video(c).topicIds.includes(id)));
      break;
    }
  }
  const seen = o.seen ?? new Set<string>();
  const rank = (c: Clip) => Number(seen.has(c.id)) * 10 + (chip.kind === 'forYou' ? FIT_ORDER[fit(c)] : 0);
  return list
    .map((c, i) => ({ c, i }))
    .sort((a, b) => rank(a.c) - rank(b.c) || a.i - b.i)
    .map((x) => x.c);
}

/** The clip before and after `id` in the queue (none past either end). */
export function neighbours(queue: readonly Clip[], id: string): { prev: Clip | null; next: Clip | null } {
  const i = queue.findIndex((c) => c.id === id);
  if (i < 0) return { prev: null, next: queue[0] ?? null };
  return { prev: queue[i - 1] ?? null, next: queue[i + 1] ?? null };
}

/** The clip's own subtitle lines. */
export function clipCues(cues: readonly Cue[], clip: Clip): Cue[] {
  return cues.filter((c) => c.i >= clip.firstCue && c.i <= clip.lastCue);
}

/** The video's ranked words (Watch's "New words") that the clip says, in rank order. */
export function clipWords(dict: Dict, cues: readonly Cue[], level: Level, limit = 8): string[] {
  const said = new Set<string>();
  for (const c of cues) for (const tk of tokenize(c.en)) if (tk.word) said.add(lemmaOf(dict, tk.word) ?? '');
  return newWordsFor(
    dict.vocab.filter((v) => said.has(v.lemma)),
    level,
    new Set(),
    limit,
  ).map((v) => v.lemma);
}

/** The first of `cues` that says `lemma` (where a saved word was heard). */
export function cueWith(dict: Dict, cues: readonly Cue[], lemma: string): Cue | null {
  return cues.find((c) => tokenize(c.en).some((tk) => tk.word && lemmaOf(dict, tk.word) === lemma)) ?? null;
}

/** ↑ / ↓ move through the queue, unless the key belongs to a field, a dialog or a slider. */
export function clipKey(e: Pick<KeyboardEvent, 'key' | 'ctrlKey' | 'metaKey' | 'altKey'>, target: EventTarget | null): 'prev' | 'next' | null {
  if (e.ctrlKey || e.metaKey || e.altKey) return null;
  if (e.key !== 'ArrowUp' && e.key !== 'ArrowDown') return null;
  const el = target instanceof Element ? target : null;
  if (el?.closest('input, textarea, select, [contenteditable="true"], [aria-modal="true"], [role="slider"], [role="dialog"]')) return null;
  return e.key === 'ArrowUp' ? 'prev' : 'next';
}

export const videoOf = (lib: Library, clip: Clip): VideoCard => lib.videos.find((v) => v.id === clip.videoId)!;
