import { readdir, readFile } from 'node:fs/promises';
import path from 'node:path';
import { config } from './config';

/** "The library today" numbers on the landing page, counted from the library data. */
export interface LibraryStats {
  videos: number;
  clips: number;
  lines: number;
  words: number;
  /** When the data was exported (ISO 8601). */
  exportedAt: string;
}

const count = (v: unknown, key: string): unknown[] => {
  const list = typeof v === 'object' && v !== null ? (v as Record<string, unknown>)[key] : undefined;
  return Array.isArray(list) ? list : [];
};

async function readJson(file: string): Promise<unknown> {
  try {
    return JSON.parse(await readFile(file, 'utf8')) as unknown;
  } catch {
    return null;
  }
}

/**
 * Counts videos, clips, subtitle lines and dictionary words in a library export
 * (deploy/web-preview/data layout). Missing or broken files count as zero, so the
 * page still builds; numbers are never invented.
 */
export async function libraryStats(dir: string = config.staticDataDir): Promise<LibraryStats> {
  const catalog = await readJson(path.join(dir, 'catalog.json'));
  const videos = count(catalog, 'videos');
  const clips = count(await readJson(path.join(dir, 'clips.json')), 'clips');
  const dict = await readJson(path.join(dir, 'dict.vi.json'));
  const entries = typeof dict === 'object' && dict !== null ? (dict as Record<string, unknown>).entries : undefined;
  const words = typeof entries === 'object' && entries !== null ? Object.keys(entries).length : 0;

  let lines = 0;
  let files: string[] = [];
  try {
    files = (await readdir(path.join(dir, 'subs'))).filter((f) => f.endsWith('.json'));
  } catch {
    files = [];
  }
  for (const f of files) lines += count(await readJson(path.join(dir, 'subs', f)), 'cues').length;

  const exported = typeof catalog === 'object' && catalog !== null ? (catalog as Record<string, unknown>).exported_at : undefined;
  return { videos: videos.length, clips: clips.length, lines, words, exportedAt: typeof exported === 'string' ? exported : '' };
}

/** "December 2026" / "tháng 12 năm 2026" for the library note; empty when unknown. */
export function libraryMonth(iso: string, locale: 'en' | 'vi'): string {
  const d = new Date(iso);
  if (!iso || Number.isNaN(d.getTime())) return '';
  return new Intl.DateTimeFormat(locale === 'vi' ? 'vi-VN' : 'en-US', { month: 'long', year: 'numeric', timeZone: 'UTC' }).format(d);
}
