import { describe, expect, it } from 'vitest';
import { absoluteUrl, appChannelUrl, trimBase, watchUrl } from './config';
import { youtubeThumb } from './thumbs';

describe('config helpers', () => {
  it('normalises base URLs', () => {
    expect(trimBase('https://a.test///')).toBe('https://a.test');
    expect(trimBase('  ', 'https://fallback.test/')).toBe('https://fallback.test');
    expect(trimBase(undefined)).toBe('');
  });

  it('builds absolute and app URLs', () => {
    expect(absoluteUrl('/videos/x', 'https://a.test/')).toBe('https://a.test/videos/x');
    expect(absoluteUrl('privacy', 'https://a.test')).toBe('https://a.test/privacy');
    expect(absoluteUrl('https://other.test/x', 'https://a.test')).toBe('https://other.test/x');
    expect(watchUrl('FbSNfj2S6Pw', 'https://app.test/')).toBe('https://app.test/watch/FbSNfj2S6Pw');
    expect(appChannelUrl('UCoOae5nYA7VqaXzerajD0lg', 'https://app.test')).toBe('https://app.test/channel/UCoOae5nYA7VqaXzerajD0lg');
  });

  it('links thumbnails straight to i.ytimg.com', () => {
    expect(youtubeThumb('FbSNfj2S6Pw')).toBe('https://i.ytimg.com/vi/FbSNfj2S6Pw/hqdefault.jpg');
    expect(youtubeThumb('FbSNfj2S6Pw', 'max')).toBe('https://i.ytimg.com/vi/FbSNfj2S6Pw/maxresdefault.jpg');
  });
});
