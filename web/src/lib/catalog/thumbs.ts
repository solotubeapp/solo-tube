/**
 * YouTube thumbnail URL on i.ytimg.com (linked, never proxied or re-hosted).
 * hq = 480x360 (letterboxed 16:9, cropped by object-fit), max = 1280x720 (not always present).
 */
export function youtubeThumb(videoId: string, size: 'hq' | 'max' | 'sd' = 'hq'): string {
  const file = size === 'max' ? 'maxresdefault' : size === 'sd' ? 'sddefault' : 'hqdefault';
  return `https://i.ytimg.com/vi/${encodeURIComponent(videoId)}/${file}.jpg`;
}
