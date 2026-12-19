import type { Metadata } from 'next';
import { notFound } from 'next/navigation';
import { messages, type Locale } from '@/i18n/messages';
import { getLibrary, getWatch } from '@/lib/data/library';
import { ClipsView } from '@/components/clips/ClipsView';

export async function clipParams(): Promise<{ id: string }[]> {
  return (await getLibrary()).clips.map((c) => ({ id: c.id }));
}

const alternates = (path: string, locale: Locale) => ({ canonical: locale === 'vi' ? `/vi${path}` : path, languages: { en: path, vi: `/vi${path}` } });

/** /clips, or one clip's page (shared links, search engines). */
export async function clipsMetadata(id: string | null, locale: Locale): Promise<Metadata> {
  const t = messages(locale);
  if (id === null) return { title: t.clips.title, description: t.clips.description, alternates: alternates('/clips', locale) };
  const lib = await getLibrary();
  const clip = lib.clips.find((c) => c.id === id);
  if (!clip) return { title: t.clips.notFound, robots: { index: false } };
  const video = lib.videos.find((v) => v.id === clip.videoId)!;
  return {
    title: clip.title,
    description: `${video.channel.title} · ${video.title}. ${t.clips.description}`,
    alternates: alternates(`/clips/${clip.id}`, locale),
  };
}

/** Clips: the queue's first clip, or the clip in the address with its subtitles from the build. */
export async function ClipsRoute({ id }: { id: string | null }) {
  const library = await getLibrary();
  if (id === null) return <ClipsView library={library} initial={null} />;
  const clip = library.clips.find((c) => c.id === id);
  if (!clip) notFound();
  // Clips are only listed for videos in the catalog.
  const cues = (await getWatch(clip.videoId))!.cues;
  return <ClipsView key={id} library={library} initial={{ clip, cues }} />;
}
