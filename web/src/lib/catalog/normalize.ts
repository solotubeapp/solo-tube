import type { Channel, Cue, VideoCard, VideoDetail } from './types';

// The API and the static export share the API's snake_case JSON. These turn it into the
// site's types and drop anything malformed instead of throwing during a render.

type Raw = Record<string, unknown>;

const isObj = (v: unknown): v is Raw => typeof v === 'object' && v !== null && !Array.isArray(v);
const str = (v: unknown): string => (typeof v === 'string' ? v : '');
const num = (v: unknown): number => (typeof v === 'number' && Number.isFinite(v) ? v : 0);

export const VIDEO_ID = /^[A-Za-z0-9_-]{11}$/;
export const CHANNEL_ID = /^UC[A-Za-z0-9_-]{22}$/;
export const TOPIC_SLUG = /^[a-z0-9-]{1,40}$/;

export function toCard(raw: unknown): VideoCard | null {
  if (!isObj(raw) || !VIDEO_ID.test(str(raw.id))) return null;
  const ch = isObj(raw.channel) ? raw.channel : {};
  return {
    id: str(raw.id),
    title: str(raw.title),
    thumbnailUrl: str(raw.thumbnail_url),
    durationSec: Math.max(0, Math.round(num(raw.duration_sec))),
    publishedAt: str(raw.published_at),
    level: num(raw.level),
    cefr: str(raw.cefr),
    topicIds: Array.isArray(raw.topic_ids) ? raw.topic_ids.filter((t): t is number => typeof t === 'number') : [],
    channel: { id: str(ch.id), title: str(ch.title), thumbnailUrl: str(ch.thumbnail_url) },
  };
}

export function toCards(raw: unknown): VideoCard[] {
  return Array.isArray(raw) ? raw.map(toCard).filter((c): c is VideoCard => c !== null) : [];
}

export function toDetail(raw: unknown): VideoDetail | null {
  const card = toCard(raw);
  if (!card || !isObj(raw)) return null;
  return { ...card, description: str(raw.description) };
}

export function toCues(raw: unknown): Cue[] {
  const list = isObj(raw) && Array.isArray(raw.cues) ? raw.cues : [];
  const out: Cue[] = [];
  for (const c of list) {
    if (!isObj(c) || typeof c.en !== 'string') continue;
    out.push({ i: num(c.i), s: num(c.s), e: num(c.e), en: c.en, vi: str(c.tr) });
  }
  return out;
}

export function toChannel(raw: unknown): Channel | null {
  if (!isObj(raw) || !CHANNEL_ID.test(str(raw.id))) return null;
  return {
    id: str(raw.id),
    title: str(raw.title),
    handle: typeof raw.handle === 'string' && raw.handle !== '' ? raw.handle : null,
    thumbnailUrl: str(raw.thumbnail_url),
    description: str(raw.description),
    videoCount: num(raw.video_count),
    levelMin: num(raw.level_min),
    levelMax: num(raw.level_max),
    topicId: typeof raw.topic_id === 'number' ? raw.topic_id : null,
  };
}
