import type { Metadata } from 'next';
import { notFound } from 'next/navigation';
import { messages, type Locale } from '@/i18n';
import { config } from '@/lib/catalog/config';
import { jsonLd, videoJsonLd, videoPageDescription } from '@/lib/catalog/seo';
import { youtubeThumb } from '@/lib/catalog/thumbs';
import { TOPICS } from '@/lib/catalog/topics';
import { getLibrary, getWatch } from '@/lib/data/library';
import { WatchView } from '@/components/watch/WatchView';

/** Every video in the library is pre-rendered (static preview); the API build renders on demand. */
export async function watchParams(): Promise<{ id: string }[]> {
  return (await getLibrary()).videos.map((v) => ({ id: v.id }));
}

export async function watchMetadata(id: string, locale: Locale): Promise<Metadata> {
  const data = await getWatch(id);
  if (!data) return { title: messages(locale).watch.notFound, robots: { index: false } };
  const v = data.video;
  const path = `/watch/${v.id}`;
  const description = videoPageDescription(
    v,
    TOPICS.filter((t) => v.topicIds.includes(t.id)),
  );
  return {
    title: v.title,
    description,
    alternates: { canonical: locale === 'vi' ? `/vi${path}` : path, languages: { en: path, vi: `/vi${path}` } },
    openGraph: {
      type: 'video.other',
      title: v.title,
      description,
      url: locale === 'vi' ? `/vi${path}` : path,
      images: [{ url: youtubeThumb(v.id, 'hq'), width: 480, height: 360 }],
    },
  };
}

export async function WatchRoute({ id }: { id: string; locale: Locale }) {
  const [data, library] = await Promise.all([getWatch(id), getLibrary()]);
  if (!data) notFound();
  return (
    <>
      <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: jsonLd(videoJsonLd(data.video, { base: config.siteBase })) }} />
      <WatchView key={id} video={data.video} cues={data.cues} library={library} />
    </>
  );
}
