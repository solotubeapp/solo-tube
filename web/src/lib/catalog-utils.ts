import type { VideoCard } from './types';

/**
 * Reorders videos so the same channel doesn't appear twice in a row where avoidable,
 * keeping each channel's own order (round-robin over channels in first-seen order).
 */
export function interleaveByChannel(videos: readonly VideoCard[]): VideoCard[] {
  const queues = new Map<string, VideoCard[]>();
  for (const v of videos) {
    const q = queues.get(v.channel.id);
    if (q) q.push(v);
    else queues.set(v.channel.id, [v]);
  }
  const out: VideoCard[] = [];
  while (out.length < videos.length) {
    for (const q of queues.values()) {
      const next = q.shift();
      if (next) out.push(next);
    }
  }
  return out;
}

/** Drops duplicate ids, keeping the first occurrence. */
export function uniqueById<T extends { id: string }>(items: readonly T[]): T[] {
  const seen = new Set<string>();
  return items.filter((i) => (seen.has(i.id) ? false : (seen.add(i.id), true)));
}

/** Videos to suggest under a video: same channel first, then same topics, never itself. */
export function relatedVideos(video: VideoCard, pool: readonly VideoCard[], limit: number): VideoCard[] {
  const others = pool.filter((v) => v.id !== video.id);
  const sameChannel = others.filter((v) => v.channel.id === video.channel.id);
  const sameTopic = others.filter((v) => v.topicIds.some((t) => video.topicIds.includes(t)));
  return uniqueById([...sameChannel, ...sameTopic, ...others]).slice(0, limit);
}
