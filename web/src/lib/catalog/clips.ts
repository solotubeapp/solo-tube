import type { VideoCard } from './types';

/** A short lesson cut from a video (deploy/web-preview/data/clips.json, API /v1/clips). */
export interface Clip {
  id: string;
  videoId: string;
  start: number;
  end: number;
  /** First and last subtitle line (cue `i`) in the clip. */
  firstCue: number;
  lastCue: number;
  title: string;
  cefr: string;
}

type Raw = Record<string, unknown>;
const num = (v: unknown) => (typeof v === 'number' && Number.isFinite(v) ? v : NaN);

export function toClip(raw: unknown): Clip | null {
  if (!raw || typeof raw !== 'object') return null;
  const r = raw as Raw;
  const c: Clip = {
    id: typeof r.id === 'string' ? r.id : '',
    videoId: typeof r.video_id === 'string' ? r.video_id : '',
    start: num(r.start_sec),
    end: num(r.end_sec),
    firstCue: num(r.first_cue),
    lastCue: num(r.last_cue),
    title: typeof r.title === 'string' ? r.title : '',
    cefr: typeof r.cefr === 'string' ? r.cefr : '',
  };
  const ok =
    /^[A-Za-z0-9-]{1,64}$/.test(c.id) &&
    /^[A-Za-z0-9_-]{11}$/.test(c.videoId) &&
    c.end > c.start &&
    c.title !== '' &&
    [c.firstCue, c.lastCue].every(Number.isFinite);
  return ok ? c : null;
}

export function toClips(raw: unknown): Clip[] {
  const list = raw && typeof raw === 'object' && Array.isArray((raw as Raw).clips) ? ((raw as Raw).clips as unknown[]) : [];
  return list.map(toClip).filter((c): c is Clip => c !== null);
}

/** Clips whose video is in the catalog, in video order then by start. */
export function clipsInCatalog(clips: readonly Clip[], videos: readonly VideoCard[]): Clip[] {
  const order = new Map(videos.map((v, i) => [v.id, i]));
  return clips.filter((c) => order.has(c.videoId)).sort((a, b) => order.get(a.videoId)! - order.get(b.videoId)! || a.start - b.start);
}
