import { describe, expect, it } from 'vitest';
import { breadcrumbJsonLd, buildSitemap, groupSentences, jsonLd, transcriptExcerpt, videoJsonLd, videoPageDescription } from './seo';
import type { Cue, VideoDetail } from './types';

const video: VideoDetail = {
  id: 'FbSNfj2S6Pw',
  title: '5 Essential Tips for Long-Lasting Productivity',
  thumbnailUrl: 'https://i.ytimg.com/vi/FbSNfj2S6Pw/maxresdefault.jpg',
  durationSec: 838,
  publishedAt: '2021-05-21T14:03:18Z',
  level: 7.2,
  cefr: 'B2',
  topicIds: [4, 1],
  channel: { id: 'UCoOae5nYA7VqaXzerajD0lg', title: 'Ali Abdaal', thumbnailUrl: '' },
  description: 'spammy links',
};

const cue = (i: number, en: string, vi = `vi ${i}`): Cue => ({ i, s: i * 2, e: i * 2 + 2, en, vi });

describe('transcript', () => {
  it('joins fragments into sentences', () => {
    const lines = groupSentences([cue(1, 'All right, so the truth'), cue(2, 'is simple.'), cue(3, 'Next one'), cue(4, 'ends here!')]);
    expect(lines).toEqual([
      { s: 2, en: 'All right, so the truth is simple.', vi: 'vi 1 vi 2' },
      { s: 6, en: 'Next one ends here!', vi: 'vi 3 vi 4' },
    ]);
  });

  it('splits long runs and skips empty cues', () => {
    const lines = groupSentences([cue(1, 'a'.repeat(30)), cue(2, ''), cue(3, 'b'.repeat(30))], 40);
    expect(lines.map((l) => l.en)).toEqual(['a'.repeat(30), 'b'.repeat(30)]);
  });

  it('keeps only translated lines in the excerpt', () => {
    const lines = transcriptExcerpt([cue(1, 'One.', ''), cue(2, 'Two.'), cue(3, 'Three.')], 1);
    expect(lines).toEqual([{ s: 4, en: 'Two.', vi: 'vi 2' }]);
  });
});

describe('structured data', () => {
  it('describes the video for schema.org with a youtube-nocookie embed', () => {
    const ld = videoJsonLd(video, { base: 'https://watchsolotube.com', transcript: [{ s: 0, en: 'Hello.', vi: 'Chào.' }] });
    expect(ld['@type']).toBe('VideoObject');
    expect(ld.embedUrl).toBe('https://www.youtube-nocookie.com/embed/FbSNfj2S6Pw');
    expect(ld.url).toBe('https://watchsolotube.com/videos/FbSNfj2S6Pw');
    expect(ld.duration).toBe('PT13M58S');
    expect(ld.uploadDate).toBe('2021-05-21T14:03:18Z');
    expect(ld.transcript).toBe('Hello.');
    expect(ld.potentialAction.target).toMatch(/\/watch\/FbSNfj2S6Pw$/);
    expect(ld.description).not.toContain('spammy');
  });

  it('escapes JSON-LD so it cannot close the script tag', () => {
    const out = jsonLd({ name: '</script><script>alert(1)</script> & co' });
    expect(out).not.toContain('<');
    expect(out).not.toContain('>');
    expect(JSON.parse(out).name).toBe('</script><script>alert(1)</script> & co');
  });

  it('builds breadcrumbs with absolute URLs', () => {
    const ld = breadcrumbJsonLd(
      [
        { name: 'Home', path: '/' },
        { name: 'Tech', path: '/topics/tech' },
      ],
      'https://x.test/',
    );
    expect(ld.itemListElement[1]).toEqual({ '@type': 'ListItem', position: 2, name: 'Tech', item: 'https://x.test/topics/tech' });
  });

  it('writes a meta description with level, length and topics', () => {
    const d = videoPageDescription(video, [{ id: 4, slug: 'daily', name: 'Daily Life & Vlog' }]);
    expect(d).toContain('by Ali Abdaal (B2 level, 14 min)');
    expect(d).toContain('Topics: Daily Life & Vlog.');
    expect(d.length).toBeLessThanOrEqual(300);
  });
});

describe('sitemap', () => {
  it('lists pages, topics, channels and videos', () => {
    const now = new Date('2026-12-18T00:00:00Z');
    const map = buildSitemap(
      {
        videos: [{ id: 'FbSNfj2S6Pw', channelId: 'UCoOae5nYA7VqaXzerajD0lg', updatedAt: '2026-12-01T00:00:00Z' }],
        channels: [{ id: 'UCoOae5nYA7VqaXzerajD0lg', updatedAt: 'garbage' }],
        topics: ['tech'],
      },
      'https://watchsolotube.com',
      now,
    );
    const urls = map.map((e) => e.url);
    expect(urls).toContain('https://watchsolotube.com/');
    expect(urls).toContain('https://watchsolotube.com/vi');
    expect(urls).toContain('https://watchsolotube.com/privacy');
    expect(urls).toContain('https://watchsolotube.com/topics/tech');
    expect(urls).toContain('https://watchsolotube.com/channels/UCoOae5nYA7VqaXzerajD0lg');
    const v = map.find((e) => e.url.endsWith('/videos/FbSNfj2S6Pw'));
    expect(v?.lastModified).toEqual(new Date('2026-12-01T00:00:00Z'));
    expect(map.find((e) => e.url.includes('/channels/'))?.lastModified).toEqual(now);
    expect(map[0]?.alternates?.languages).toEqual({ en: 'https://watchsolotube.com/', vi: 'https://watchsolotube.com/vi' });
  });
});
