import type { Clip } from '@/lib/catalog/clips';
import type { VideoCard } from '@/lib/catalog/types';
import type { ChannelSummary, Library } from '@/lib/data/library';
import { dayOf, isFinished, type LearnerState, type Progress } from '@/lib/store/learner';

export interface HistoryItem {
  video: VideoCard;
  /** Share watched, 0..1 (1 when finished). */
  progress: number;
  at: number;
}

/** "today", "yesterday", or the local day ("2026-12-17") a group of history belongs to. */
export type HistoryDay = 'today' | 'yesterday' | string;

/** How much was watched; the catalog length stands in when YouTube never reported one. */
export const watchedShare = (p: Progress, v: VideoCard) => {
  const dur = p.dur > 0 ? p.dur : v.durationSec;
  return isFinished({ ...p, dur }) ? 1 : dur > 0 ? Math.min(1, p.t / dur) : 0;
};

/** Watched videos, most recent first, grouped by local day. Videos no longer in the library are left out. */
export function historyGroups(progress: LearnerState['progress'], videos: readonly VideoCard[], now: number): { day: HistoryDay; items: HistoryItem[] }[] {
  const byId = new Map(videos.map((v) => [v.id, v]));
  const today = dayOf(now);
  const yesterday = dayOf(now - 86_400_000);
  const groups: { day: HistoryDay; items: HistoryItem[] }[] = [];
  const items = Object.entries(progress)
    .filter(([id]) => byId.has(id))
    .sort((a, b) => b[1].at - a[1].at)
    .map(([id, p]) => ({ video: byId.get(id)!, progress: watchedShare(p, byId.get(id)!), at: p.at }));
  for (const it of items) {
    const d = dayOf(it.at);
    const day = d === today ? 'today' : d === yesterday ? 'yesterday' : d;
    const last = groups.at(-1);
    if (last?.day === day) last.items.push(it);
    else groups.push({ day, items: [it] });
  }
  return groups;
}

/** Saved clips and videos (newest saved first: the lists keep that order), still in the library. */
export function savedItems(s: Pick<LearnerState, 'savedClips' | 'savedVideos'>, library: Pick<Library, 'clips' | 'videos'>) {
  const videos = new Map(library.videos.map((v) => [v.id, v]));
  const clips = new Map(library.clips.map((c) => [c.id, c]));
  return {
    clips: s.savedClips.flatMap((id) => {
      const clip = clips.get(id);
      const video = clip && videos.get(clip.videoId);
      return clip && video ? [{ clip, video }] : [];
    }) as { clip: Clip; video: VideoCard }[],
    videos: s.savedVideos.flatMap((id) => (videos.has(id) ? [videos.get(id)!] : [])),
  };
}

/** Followed channels (in follow order) and their videos, newest first. */
export function followed(s: Pick<LearnerState, 'follows'>, library: Pick<Library, 'channels' | 'videos'>): { channels: ChannelSummary[]; latest: VideoCard[] } {
  const byId = new Map(library.channels.map((c) => [c.id, c]));
  const channels = s.follows.flatMap((id) => (byId.has(id) ? [byId.get(id)!] : []));
  const ids = new Set(channels.map((c) => c.id));
  const latest = library.videos.filter((v) => ids.has(v.channel.id)).sort((a, b) => b.publishedAt.localeCompare(a.publishedAt));
  return { channels, latest };
}

/** Removes one video from history. */
export function forget(s: LearnerState, videoId: string): LearnerState {
  const progress = { ...s.progress };
  delete progress[videoId];
  return { ...s, progress };
}

export const clearHistory = (s: LearnerState): LearnerState => ({ ...s, progress: {} });
