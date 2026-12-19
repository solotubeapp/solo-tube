import { afterEach, describe, expect, it, vi } from 'vitest';
import { cefrName } from './format';
import { baseMetadata, viewport } from './metadata';
import { toCards, toChannel, toCues, toDetail } from './normalize';
import { youtubeThumb } from './thumbs';
import { topicById, TOPICS } from './topics';

afterEach(() => {
  vi.unstubAllEnvs();
  vi.resetModules();
});

describe('catalog odds and ends', () => {
  it('normalises odd API shapes', () => {
    expect(toCards('x')).toEqual([]);
    expect(toDetail(null)).toBeNull();
    expect(toCues('x')).toEqual([]);
    expect(toChannel({ id: 'UCoOae5nYA7VqaXzerajD0lg', handle: '@ali' })?.handle).toBe('@ali');
  });

  it('names levels, thumbnails and topics', () => {
    expect(cefrName('B2+')).toBe('Upper intermediate');
    expect(cefrName('Z9')).toBe('');
    expect(youtubeThumb('FbSNfj2S6Pw', 'sd')).toBe('https://i.ytimg.com/vi/FbSNfj2S6Pw/sddefault.jpg');
    expect(topicById(2)?.slug).toBe('tech');
    expect(topicById(99, TOPICS)).toBeUndefined();
  });

  it('gives every page its defaults', () => {
    expect(viewport.colorScheme).toBe('dark light');
    expect(baseMetadata('en').openGraph).toMatchObject({ locale: 'en_US' });
    expect(baseMetadata('vi').openGraph).toMatchObject({ locale: 'vi_VN' });
  });

  it('uses the Go API when API_BASE is set, and a custom data folder', async () => {
    vi.stubEnv('API_BASE', 'https://api.test/');
    vi.stubEnv('STATIC_DATA_DIR', '/tmp/solo-data');
    const { config } = await import('./config');
    expect(config.apiBase).toBe('https://api.test');
    expect(config.staticDataDir).toBe('/tmp/solo-data');
    const { catalog } = await import('./catalog');
    expect(catalog().kind).toBe('api');
    expect(catalog()).toBe(catalog());
  });
});

describe('structured data', () => {
  it('describes a bare video, lists and the organisation', async () => {
    const { itemListJsonLd, organizationJsonLd, videoJsonLd, videoPageTitle } = await import('./seo');
    const { config } = await import('./config');
    const bare = {
      id: 'FbSNfj2S6Pw',
      title: 'T',
      thumbnailUrl: '',
      durationSec: 60,
      publishedAt: '',
      level: 0,
      cefr: '',
      topicIds: [],
      channel: { id: 'UC', title: 'C', thumbnailUrl: '' },
      description: '',
    };
    const ld = videoJsonLd(bare);
    expect(ld.thumbnailUrl).toEqual(['https://i.ytimg.com/vi/FbSNfj2S6Pw/hqdefault.jpg']);
    expect(ld).not.toHaveProperty('uploadDate');
    expect(ld).not.toHaveProperty('transcript');
    expect(ld.educationalLevel).toBeUndefined();
    expect(ld.url).toBe(`${config.siteBase}/watch/FbSNfj2S6Pw`);
    expect(videoPageTitle(bare)).toBe('T – learn English with bilingual subtitles');
    expect(itemListJsonLd('Tech', [bare]).itemListElement[0]).toMatchObject({ position: 1, url: `${config.siteBase}/watch/FbSNfj2S6Pw` });
    expect(itemListJsonLd('Tech', [], 'https://x.test').itemListElement).toEqual([]);
    expect(JSON.stringify(organizationJsonLd())).toContain('EducationalApplication');
    expect(JSON.stringify(organizationJsonLd('https://x.test'))).toContain('https://x.test/logo.png');
  });
});
