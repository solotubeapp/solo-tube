import { readFile } from 'node:fs/promises';
import path from 'node:path';
import { cache } from 'react';
import { catalog } from '@/lib/catalog/catalog';
import { clipsInCatalog, toClips, type Clip } from '@/lib/catalog/clips';
import { config } from '@/lib/catalog/config';
import type { Cue, VideoCard, VideoDetail } from '@/lib/catalog/types';

/** A channel as the web app lists it: its videos and clips on Solo Tube. */
export interface ChannelSummary {
  id: string;
  title: string;
  thumbnailUrl: string;
  videoIds: string[];
  clipCount: number;
}

/**
 * The whole browsable library, small enough to hand to the client (the preview has six
 * videos and 28 clips; the API version pages it). Home, Up next, Clips and Search use it.
 */
export interface Library {
  videos: VideoCard[];
  clips: Clip[];
  channels: ChannelSummary[];
}

export function channelsOf(videos: readonly VideoCard[], clips: readonly Clip[]): ChannelSummary[] {
  const byId = new Map<string, ChannelSummary>();
  for (const v of videos) {
    const c = byId.get(v.channel.id) ?? { id: v.channel.id, title: v.channel.title, thumbnailUrl: v.channel.thumbnailUrl, videoIds: [], clipCount: 0 };
    c.videoIds.push(v.id);
    byId.set(v.channel.id, c);
  }
  const channelOfVideo = new Map(videos.map((v) => [v.id, v.channel.id]));
  for (const k of clips) byId.get(channelOfVideo.get(k.videoId)!)!.clipCount++;
  return [...byId.values()];
}

async function readClips(dir: string): Promise<Clip[]> {
  try {
    return toClips(JSON.parse(await readFile(path.join(dir, 'clips.json'), 'utf8')));
  } catch {
    return [];
  }
}

export async function loadLibrary(dir: string = config.staticDataDir, src = catalog()): Promise<Library> {
  const videos = await src.featured(1000);
  const clips = clipsInCatalog(await readClips(dir), videos);
  return { videos, clips, channels: channelsOf(videos, clips) };
}

export const getLibrary = cache(() => loadLibrary());

export interface WatchData {
  video: VideoDetail;
  cues: Cue[];
}

export async function loadWatch(id: string, src = catalog()): Promise<WatchData | null> {
  const video = await src.video(id);
  if (!video) return null;
  return { video, cues: await src.subtitles(id) };
}

export const getWatch = cache((id: string) => loadWatch(id));
