import path from 'node:path';
import { mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { describe, expect, it, vi } from 'vitest';
import { ApiError, createApiSource } from './api-source';
import { interleaveByChannel, relatedVideos, uniqueById } from './catalog-utils';
import { toCard, toChannel, toCues } from './normalize';
import { createStaticSource } from './static-source';
import type { VideoCard } from './types';

const DATA = path.resolve(import.meta.dirname, '../../../../deploy/web-preview/data');

const card = (id: string, channel: string, topics: number[] = []): VideoCard => ({
  id,
  title: id,
  thumbnailUrl: '',
  durationSec: 60,
  publishedAt: '',
  level: 5,
  cefr: 'B1',
  topicIds: topics,
  channel: { id: channel, title: channel, thumbnailUrl: '' },
});

describe('normalize', () => {
  it('maps API cards and rejects bad ids', () => {
    const c = toCard({ id: 'FbSNfj2S6Pw', title: 'T', duration_sec: 12.6, topic_ids: [1, 'x'], channel: { id: 'UC', title: 'C' } });
    expect(c).toMatchObject({ id: 'FbSNfj2S6Pw', durationSec: 13, topicIds: [1], channel: { title: 'C' } });
    expect(toCard({ id: 'bad id' })).toBeNull();
    expect(toCard(null)).toBeNull();
  });

  it('maps cues (tr -> vi) and channels', () => {
    expect(toCues({ cues: [{ i: 1, s: 0, e: 1, en: 'Hi', tr: 'Chào' }, { i: 2 }] })).toEqual([{ i: 1, s: 0, e: 1, en: 'Hi', vi: 'Chào' }]);
    expect(toChannel({ id: 'UCoOae5nYA7VqaXzerajD0lg', title: 'A', handle: '', topic_id: 4 })).toMatchObject({ handle: null, topicId: 4 });
    expect(toChannel({ id: 'nope' })).toBeNull();
  });
});

describe('catalog utils', () => {
  it('alternates channels and dedupes', () => {
    const list = [card('a1aaaaaaaaa', 'A'), card('a2aaaaaaaaa', 'A'), card('b1bbbbbbbbb', 'B')];
    expect(interleaveByChannel(list).map((v) => v.id)).toEqual(['a1aaaaaaaaa', 'b1bbbbbbbbb', 'a2aaaaaaaaa']);
    expect(uniqueById([...list, list[0]!])).toHaveLength(3);
  });

  it('suggests same channel, then same topic, never the video itself', () => {
    const v = card('v0vvvvvvvvv', 'A', [2]);
    const pool = [v, card('x1xxxxxxxxx', 'B', [9]), card('t1ttttttttt', 'C', [2]), card('a1aaaaaaaaa', 'A', [5])];
    expect(relatedVideos(v, pool, 3).map((x) => x.id)).toEqual(['a1aaaaaaaaa', 't1ttttttttt', 'x1xxxxxxxxx']);
  });
});

describe('static source (deploy/web-preview/data)', () => {
  const src = createStaticSource(DATA);

  it('loads videos with bilingual subtitles', async () => {
    const v = await src.video('FbSNfj2S6Pw');
    expect(v?.channel.title).toBe('Ali Abdaal');
    expect(v?.cefr).toBe('B2');
    const cues = await src.subtitles('FbSNfj2S6Pw');
    expect(cues.length).toBeGreaterThan(100);
    expect(cues[0]?.vi).not.toBe('');
    expect(await src.video('AAAAAAAAAAA')).toBeNull();
    expect(await src.video('../../etc')).toBeNull();
    expect(await src.subtitles('../catalog')).toEqual([]);
  });

  it('derives channel and topic pages', async () => {
    const ch = await src.channel('UCBJycsmduvYEL83R_U4JriQ');
    expect(ch?.channel.title).toBe('Marques Brownlee');
    expect(ch?.videos).toHaveLength(2);
    expect(ch?.channel.topicId).toBe(2);
    expect(await src.channel('UCxxxxxxxxxxxxxxxxxxxxxx')).toBeNull();
    const tech = await src.topic('tech');
    expect(tech?.topic.name).toBe('Tech & AI');
    expect(tech?.videos.every((v) => v.topicIds.includes(2))).toBe(true);
    expect(await src.topic('nope')).toBeNull();
  });

  it('builds the sitemap and a varied featured list', async () => {
    const sm = await src.sitemap();
    expect(sm.videos).toHaveLength(6);
    expect(sm.channels).toHaveLength(5);
    expect(sm.topics).toHaveLength(10);
    const featured = await src.featured(4);
    expect(featured).toHaveLength(4);
    expect(new Set(featured.map((v) => v.channel.id)).size).toBe(4);
  });
});

describe('api source', () => {
  const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });

  it('reads the public endpoints', async () => {
    const fetchMock = vi.fn(async (url: string | URL | Request) => {
      const u = String(url);
      if (u.endsWith('/v1/public/videos/FbSNfj2S6Pw'))
        return json({ video: { id: 'FbSNfj2S6Pw', title: 'T', description: 'D', channel: { id: 'UCoOae5nYA7VqaXzerajD0lg' } } });
      if (u.endsWith('/v1/videos/FbSNfj2S6Pw/subtitles?lang=vi')) return json({ cues: [{ i: 1, s: 0, e: 1, en: 'Hi', tr: 'Chào' }] });
      if (u.endsWith('/v1/public/channels/UCoOae5nYA7VqaXzerajD0lg'))
        return json({ channel: { id: 'UCoOae5nYA7VqaXzerajD0lg', title: 'A' }, videos: [{ id: 'FbSNfj2S6Pw', title: 'T' }] });
      if (u.endsWith('/v1/topics')) return json({ topics: [{ id: 2, slug: 'tech', name: 'Tech & AI' }] });
      if (u.endsWith('/v1/public/topics/tech')) return json({ topic: { id: 2, slug: 'tech', name: 'Tech & AI' }, videos: [{ id: 'FbSNfj2S6Pw' }] });
      if (u.endsWith('/v1/public/sitemap'))
        return json({
          videos: [{ id: 'FbSNfj2S6Pw', channel_id: 'UCoOae5nYA7VqaXzerajD0lg', updated_at: 'x' }, { id: 'bad' }],
          channels: [],
          topics: ['tech', 'BAD!'],
        });
      return json({ error: {} }, 404);
    });
    const api = createApiSource('https://api.test', fetchMock as unknown as typeof fetch);
    expect((await api.video('FbSNfj2S6Pw'))?.description).toBe('D');
    expect(await api.subtitles('FbSNfj2S6Pw')).toEqual([{ i: 1, s: 0, e: 1, en: 'Hi', vi: 'Chào' }]);
    expect((await api.channel('UCoOae5nYA7VqaXzerajD0lg'))?.videos).toHaveLength(1);
    expect((await api.topic('tech'))?.topic.name).toBe('Tech & AI');
    expect(await api.featured(3)).toHaveLength(1);
    const sm = await api.sitemap();
    expect(sm.videos).toHaveLength(1);
    expect(sm.topics).toEqual(['tech']);
    expect(await api.video('AAAAAAAAAAA')).toBeNull();
    // Invalid ids never reach the network.
    const calls = fetchMock.mock.calls.length;
    expect(await api.video('../x')).toBeNull();
    expect(await api.topic('../x')).toBeNull();
    expect(fetchMock.mock.calls.length).toBe(calls);
  });

  it('throws on server errors so the last good page stays cached', async () => {
    const api = createApiSource('https://api.test', (async () => json({}, 503)) as unknown as typeof fetch);
    await expect(api.video('FbSNfj2S6Pw')).rejects.toBeInstanceOf(ApiError);
  });
});

describe('static source edge cases', () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'st-cat-'));
  writeFileSync(
    path.join(dir, 'catalog.json'),
    JSON.stringify({
      videos: [
        { id: 'AAAAAAAAAAA', title: 'A', channel: { id: 'UCaaaaaaaaaaaaaaaaaaaaaa', title: 'Ch' }, description: 5 },
        { id: 'BBBBBBBBBBB', title: 'B', popularity: 3, topic_ids: [2], channel: { id: 'UCaaaaaaaaaaaaaaaaaaaaaa', title: 'Ch' }, description: 'D' },
        { id: 'CCCCCCCCCCC', title: 'C', channel: { id: 'UCbbbbbbbbbbbbbbbbbbbbbb', title: 'Two' } },
        { id: 'DDDDDDDDDDD', title: 'D', topic_ids: [1], channel: { id: 'UCaaaaaaaaaaaaaaaaaaaaaa', title: 'Ch' } },
        { id: 'bad' },
      ],
    }),
  );
  const src = createStaticSource(dir);

  it('fills in missing popularity, dates, descriptions and topics', async () => {
    expect((await src.video('AAAAAAAAAAA'))?.description).toBe('');
    expect((await src.video('BBBBBBBBBBB'))?.description).toBe('D');
    expect(await src.subtitles('AAAAAAAAAAA')).toEqual([]);
    expect((await src.channel('UCbbbbbbbbbbbbbbbbbbbbbb'))?.channel.topicId).toBeNull();
    // Equal weights: the lower topic id wins.
    expect((await src.channel('UCaaaaaaaaaaaaaaaaaaaaaa'))?.channel.topicId).toBe(1);
    expect(await src.channel('bad')).toBeNull();
    expect(await src.topic('../x')).toBeNull();
    expect(await src.topics()).toHaveLength(10);
    const sm = await src.sitemap();
    expect(sm.channels).toEqual([
      { id: 'UCaaaaaaaaaaaaaaaaaaaaaa', updatedAt: new Date(0).toISOString() },
      { id: 'UCbbbbbbbbbbbbbbbbbbbbbb', updatedAt: new Date(0).toISOString() },
    ]);
  });

  it('reads an export without a video list', async () => {
    const empty = mkdtempSync(path.join(tmpdir(), 'st-cat-'));
    writeFileSync(path.join(empty, 'catalog.json'), '{}');
    expect(await createStaticSource(empty).featured(5)).toEqual([]);
  });
});

describe('api source edge cases', () => {
  const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });
  const v = (id: string, ch: string) => ({ id, title: id, channel: { id: ch, title: ch } });

  it('survives odd payloads and failing topics', async () => {
    const fetchMock = vi.fn(async (url: string | URL | Request) => {
      const u = String(url);
      if (u.endsWith('/v1/topics'))
        return json({ topics: ['x', { id: 1, slug: 'news' }, { id: 2, slug: 'tech' }, { id: 3, slug: 'science' }, { id: 4, slug: 'fun' }] });
      if (u.endsWith('/v1/public/topics/news')) return json({ topic: {}, videos: [] });
      if (u.endsWith('/v1/public/topics/tech')) return json({}, 404);
      if (u.endsWith('/v1/public/topics/science')) return json({}, 500);
      if (u.endsWith('/v1/public/topics/fun'))
        return json({ topic: { id: 4, slug: 'fun', name: 'Fun' }, videos: [v('AAAAAAAAAAA', 'UCa'), v('BBBBBBBBBBB', 'UCb')] });
      if (u.endsWith('/v1/public/channels/UCaaaaaaaaaaaaaaaaaaaaaa')) return json({ channel: { id: 'nope' } });
      if (u.endsWith('/v1/public/sitemap'))
        return json({ videos: 'x', channels: [{ id: 'UCaaaaaaaaaaaaaaaaaaaaaa', updated_at: 'u' }, { id: 'bad' }], topics: 'x' });
      return json({}, 404);
    });
    const api = createApiSource('https://api.test', fetchMock as unknown as typeof fetch);
    expect((await api.topics()).map((t) => t.name)).toEqual(['news', 'tech', 'science', 'fun']);
    expect(await api.topic('news')).toBeNull();
    expect(await api.topic('tech')).toBeNull();
    expect((await api.featured(5)).map((x) => x.id)).toEqual(['AAAAAAAAAAA', 'BBBBBBBBBBB']);
    expect(await api.subtitles('../x')).toEqual([]);
    expect(await api.subtitles('AAAAAAAAAAA')).toEqual([]);
    expect(await api.channel('bad')).toBeNull();
    expect(await api.channel('UCbbbbbbbbbbbbbbbbbbbbbb')).toBeNull();
    expect(await api.channel('UCaaaaaaaaaaaaaaaaaaaaaa')).toBeNull();
    expect(await api.sitemap()).toEqual({ videos: [], channels: [{ id: 'UCaaaaaaaaaaaaaaaaaaaaaa', updatedAt: 'u' }], topics: [] });
  });

  it('reads a topics answer that is not an object', async () => {
    const api = createApiSource('https://api.test', (async () => json('x')) as unknown as typeof fetch);
    expect(await api.topics()).toEqual([]);
  });
});
