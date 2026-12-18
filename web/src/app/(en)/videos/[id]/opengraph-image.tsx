import { catalog, getSubtitles, getVideo } from '@/lib/catalog';
import { cefrBand, formatMinutes } from '@/lib/format';
import { OG_SIZE, ogCard } from '@/lib/og';
import { transcriptExcerpt } from '@/lib/seo';

export const alt = 'Learn English with this video on Solo Tube';
export const size = OG_SIZE;
export const contentType = 'image/png';
export const revalidate = 86400;

export async function generateStaticParams() {
  if (catalog().kind !== 'static') return [];
  const data = await catalog().sitemap();
  return data.videos.map((v) => ({ id: v.id }));
}

export default async function Image({ params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  const video = await getVideo(id);
  if (!video) {
    return ogCard({ title: 'Learn English with YouTube videos', subtitle: 'English + Vietnamese subtitles' });
  }
  const cues = await getSubtitles(id).catch(() => []);
  // A short, complete line reads best on the card.
  const line = transcriptExcerpt(cues, 30).find((l) => l.en.length >= 24 && l.en.length <= 56) ?? transcriptExcerpt(cues, 1)[0];
  return ogCard({
    eyebrow: `${video.channel.title} · ${formatMinutes(video.durationSec)}`,
    title: video.title,
    badge: cefrBand(video.cefr) ? video.cefr : undefined,
    en: line?.en,
    vi: line?.vi,
  });
}
