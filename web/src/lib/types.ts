export interface ChannelRef {
  id: string;
  title: string;
  thumbnailUrl: string;
}

export interface VideoCard {
  id: string;
  title: string;
  thumbnailUrl: string;
  durationSec: number;
  publishedAt: string;
  /** Difficulty on the 1-10 scale. */
  level: number;
  /** CEFR band, e.g. "B1", "B2+". */
  cefr: string;
  topicIds: number[];
  channel: ChannelRef;
}

export interface VideoDetail extends VideoCard {
  description: string;
}

/** One bilingual subtitle line. */
export interface Cue {
  i: number;
  s: number;
  e: number;
  en: string;
  vi: string;
}

export interface Topic {
  id: number;
  slug: string;
  name: string;
}

export interface Channel {
  id: string;
  title: string;
  handle: string | null;
  thumbnailUrl: string;
  description: string;
  videoCount: number;
  levelMin: number;
  levelMax: number;
  topicId: number | null;
}

export interface ChannelPage {
  channel: Channel;
  videos: VideoCard[];
}

export interface TopicPage {
  topic: Topic;
  videos: VideoCard[];
}

export interface SitemapData {
  videos: { id: string; channelId: string; updatedAt: string }[];
  channels: { id: string; updatedAt: string }[];
  topics: string[];
}

/** Where catalog pages read their data: the Go API, or the static preview export. */
export interface CatalogSource {
  readonly kind: 'api' | 'static';
  video(id: string): Promise<VideoDetail | null>;
  subtitles(id: string): Promise<Cue[]>;
  channel(id: string): Promise<ChannelPage | null>;
  topic(slug: string): Promise<TopicPage | null>;
  topics(): Promise<Topic[]>;
  /** A varied set of videos for the landing page and "more videos" lists. */
  featured(limit: number): Promise<VideoCard[]>;
  sitemap(): Promise<SitemapData>;
}
