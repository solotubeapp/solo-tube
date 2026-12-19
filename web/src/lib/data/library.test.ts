import { mkdtemp, writeFile } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { clipsInCatalog, toClip, toClips } from '@/lib/catalog/clips';
import type { CatalogSource } from '@/lib/catalog/types';
import { V1, V2, V3 } from '@/test/fixtures';
import { channelsOf, getLibrary, getWatch, loadLibrary, loadWatch } from './library';

const rawClip = { id: 'c-1', video_id: V1.id, start_sec: 10, end_sec: 30, first_cue: 2, last_cue: 5, title: 'A clip', cefr: 'B2' };

describe('clips', () => {
  it('validates clips from the export', () => {
    expect(toClip(rawClip)).toEqual({ id: 'c-1', videoId: V1.id, start: 10, end: 30, firstCue: 2, lastCue: 5, title: 'A clip', cefr: 'B2' });
    expect(toClip({ ...rawClip, cefr: 3, title: 'x' })?.cefr).toBe('');
    for (const bad of [
      null,
      'x',
      { ...rawClip, id: 'bad id' },
      { ...rawClip, video_id: 'short' },
      { ...rawClip, end_sec: 5 },
      { ...rawClip, title: 7 },
      { ...rawClip, first_cue: '1' },
      { ...rawClip, id: 1, video_id: 2 },
    ])
      expect(toClip(bad)).toBeNull();
    expect(toClips({ clips: [rawClip, null] })).toHaveLength(1);
    expect(toClips(null)).toEqual([]);
    expect(toClips({ clips: 'x' })).toEqual([]);
  });

  it('keeps clips of catalog videos, in video order then by start', () => {
    const a = toClip({ ...rawClip, id: 'a', video_id: V2.id, start_sec: 50, end_sec: 60 })!;
    const b = toClip({ ...rawClip, id: 'b', video_id: V2.id, start_sec: 5, end_sec: 9 })!;
    const c = toClip({ ...rawClip, id: 'c' })!;
    const d = toClip({ ...rawClip, id: 'd', video_id: 'zzzzzzzzzzz' })!;
    expect(clipsInCatalog([a, b, c, d], [V2, V1]).map((x) => x.id)).toEqual(['b', 'a', 'c']);
  });
});

describe('library', () => {
  const source = (over: Partial<CatalogSource> = {}): CatalogSource =>
    ({
      kind: 'static',
      featured: async () => [V1, V2, V3],
      video: async (id: string) => (id === V1.id ? V1 : null),
      subtitles: async () => [{ i: 1, s: 0, e: 1, en: 'Hi', vi: 'Chào' }],
      ...over,
    }) as CatalogSource;

  it('counts videos and clips per channel', () => {
    const clips = [toClip(rawClip)!, toClip({ ...rawClip, id: 'x', video_id: V2.id })!];
    expect(channelsOf([V1, V2, V3], clips)).toEqual([
      { id: 'ch1', title: 'Channel One', thumbnailUrl: '', videoIds: [V1.id, V3.id], clipCount: 1 },
      { id: 'ch2', title: 'Channel Two', thumbnailUrl: 'https://x/y.jpg', videoIds: [V2.id], clipCount: 1 },
    ]);
  });

  it('loads videos, clips and channels', async () => {
    const dir = await mkdtemp(path.join(os.tmpdir(), 'lib-'));
    await writeFile(path.join(dir, 'clips.json'), JSON.stringify({ clips: [rawClip] }));
    const lib = await loadLibrary(dir, source());
    expect(lib.videos).toHaveLength(3);
    expect(lib.clips.map((c) => c.id)).toEqual(['c-1']);
    expect(lib.channels).toHaveLength(2);
    // No clips file: no clips.
    expect((await loadLibrary(path.join(dir, 'none'), source())).clips).toEqual([]);
  });

  it('loads a video with its subtitles', async () => {
    expect(await loadWatch(V1.id, source())).toEqual({ video: V1, cues: [{ i: 1, s: 0, e: 1, en: 'Hi', vi: 'Chào' }] });
    expect(await loadWatch('nope', source())).toBeNull();
  });

  it('reads the preview export by default', async () => {
    const lib = await getLibrary();
    expect(lib.videos.length).toBeGreaterThan(0);
    const w = await getWatch(lib.videos[0]!.id);
    expect(w?.cues.length).toBeGreaterThan(0);
  });
});
