import { mkdtemp, mkdir, writeFile } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { libraryMonth, libraryStats } from './library';

const real = path.resolve(__dirname, '../../../deploy/web-preview/data');

describe('libraryStats', () => {
  it('counts the real library export', async () => {
    const s = await libraryStats(real);
    expect(s.videos).toBe(6);
    expect(s.clips).toBe(28);
    expect(s.lines).toBe(2095);
    expect(s.words).toBe(1858);
    expect(s.exportedAt).toMatch(/^2026-12/);
  });

  it('uses the configured data dir by default', async () => {
    expect((await libraryStats()).videos).toBeGreaterThan(0);
  });

  it('counts zero for missing or broken files, never invents numbers', async () => {
    const dir = await mkdtemp(path.join(os.tmpdir(), 'lib-'));
    expect(await libraryStats(dir)).toEqual({ videos: 0, clips: 0, lines: 0, words: 0, exportedAt: '' });
    await writeFile(path.join(dir, 'catalog.json'), '{"videos": "nope", "exported_at": 5}');
    await writeFile(path.join(dir, 'clips.json'), 'not json');
    await writeFile(path.join(dir, 'dict.vi.json'), '{"entries": null}');
    await mkdir(path.join(dir, 'subs'));
    await writeFile(path.join(dir, 'subs', 'a.vi.json'), '{"cues":[{},{}]}');
    await writeFile(path.join(dir, 'subs', 'b.vi.json'), '[]');
    await writeFile(path.join(dir, 'subs', 'notes.txt'), 'x');
    expect(await libraryStats(dir)).toEqual({ videos: 0, clips: 0, lines: 2, words: 0, exportedAt: '' });
    await writeFile(path.join(dir, 'dict.vi.json'), 'null');
    await writeFile(path.join(dir, 'catalog.json'), 'null');
    expect((await libraryStats(dir)).words).toBe(0);
  });
});

describe('libraryMonth', () => {
  it('formats the export month in each language', () => {
    expect(libraryMonth('2026-12-18T16:24:30Z', 'en')).toBe('December 2026');
    expect(libraryMonth('2026-12-18T16:24:30Z', 'vi')).toMatch(/12.*2026/);
  });
  it('is empty when unknown', () => {
    expect(libraryMonth('', 'en')).toBe('');
    expect(libraryMonth('garbage', 'en')).toBe('');
  });
});
