import type { Metadata } from 'next';
import Link from 'next/link';
import { notFound } from 'next/navigation';
import { Breadcrumbs } from '@/components/Breadcrumbs';
import { IconArrowRight, IconArrowUpRight } from '@/components/Icons';
import { LogoMark } from '@/components/Logo';
import { PageShell } from '@/components/PageShell';
import { StoreBadges } from '@/components/StoreBadges';
import { VideoCard } from '@/components/VideoCard';
import { en } from '@/content/landing';
import { catalog, getChannel, getFeatured, getSubtitles, getTopics, getVideo } from '@/lib/catalog';
import { relatedVideos } from '@/lib/catalog-utils';
import { watchUrl } from '@/lib/config';
import { cefrBand, cefrName, formatDate, formatDuration, formatLevel, formatMinutes } from '@/lib/format';
import { breadcrumbJsonLd, jsonLd, transcriptExcerpt, videoJsonLd, videoPageDescription, videoPageTitle } from '@/lib/seo';
import { youtubeThumb } from '@/lib/thumbs';
import { topicById } from '@/lib/topics';
import styles from './page.module.css';

export const revalidate = 3600;

type Props = { params: Promise<{ id: string }> };

export async function generateStaticParams() {
  // Static data: prebuild every video. API: render on first request, then cache (ISR).
  if (catalog().kind !== 'static') return [];
  const data = await catalog().sitemap();
  return data.videos.map((v) => ({ id: v.id }));
}

export async function generateMetadata({ params }: Props): Promise<Metadata> {
  const { id } = await params;
  const [video, topics] = await Promise.all([getVideo(id), getTopics()]);
  if (!video) return { title: 'Video not found', robots: { index: false } };
  const vt = video.topicIds.map((t) => topicById(t, topics)).filter((t) => t !== undefined);
  const description = videoPageDescription(video, vt);
  const title = videoPageTitle(video);
  return {
    title,
    description,
    alternates: { canonical: `/videos/${video.id}` },
    openGraph: { type: 'video.other', title, description, url: `/videos/${video.id}` },
    twitter: { title, description },
  };
}

export default async function VideoPage({ params }: Props) {
  const { id } = await params;
  const video = await getVideo(id);
  if (!video) notFound();
  const [cues, topics, channel, featured] = await Promise.all([
    getSubtitles(id).catch(() => []),
    getTopics(),
    getChannel(video.channel.id).catch(() => null),
    getFeatured(12).catch(() => []),
  ]);
  const vt = video.topicIds.map((t) => topicById(t, topics)).filter((t) => t !== undefined);
  const lines = transcriptExcerpt(cues, 12);
  const related = relatedVideos(video, [...(channel?.videos ?? []), ...featured], 6);
  const band = cefrBand(video.cefr);
  const firstTopic = vt[0];
  const crumbs = [
    { name: 'Home', path: '/' },
    ...(firstTopic ? [{ name: firstTopic.name, path: `/topics/${firstTopic.slug}` }] : []),
    { name: video.title, path: `/videos/${video.id}` },
  ];
  const watch = watchUrl(video.id);

  return (
    <PageShell>
      <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: jsonLd(videoJsonLd(video, { transcript: lines })) }} />
      <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: jsonLd(breadcrumbJsonLd(crumbs)) }} />
      <article className={`container ${styles.page}`}>
        <Breadcrumbs items={crumbs} />
        <div className={styles.layout}>
          <div className={styles.main}>
            <header className={styles.head}>
              <h1 className={styles.title}>{video.title}</h1>
              <p className={styles.byline}>
                <Link href={`/channels/${video.channel.id}`}>{video.channel.title}</Link>
                <span aria-hidden="true">·</span>
                <span>{formatMinutes(video.durationSec)}</span>
                {band ? (
                  <>
                    <span aria-hidden="true">·</span>
                    <span className="badge">{video.cefr}</span>
                  </>
                ) : null}
              </p>
            </header>

            <a className={styles.poster} href={watch} aria-label={`Watch “${video.title}” with bilingual subtitles in Solo Tube`}>
              <img src={video.thumbnailUrl || youtubeThumb(video.id, 'max')} alt="" width={1280} height={720} fetchPriority="high" decoding="async" />
              <span className={styles.posterScrim} />
              <span className={styles.posterCta}>
                <LogoMark size={26} id="vp" />
                Watch with bilingual subtitles
              </span>
              <span className={styles.posterTime}>{formatDuration(video.durationSec)}</span>
            </a>

            <section className={styles.section} aria-labelledby="transcript-title">
              <div className={styles.sectionHead}>
                <h2 id="transcript-title">Transcript preview</h2>
                <p>
                  English with <span className="native">Vietnamese</span> translation
                </p>
              </div>
              {lines.length > 0 ? (
                <ol className={styles.transcript}>
                  {lines.map((l) => (
                    <li key={l.s}>
                      <span className={styles.ts}>{formatDuration(l.s)}</span>
                      <p className={styles.en}>{l.en}</p>
                      <p className={styles.vi} lang="vi">
                        {l.vi}
                      </p>
                    </li>
                  ))}
                </ol>
              ) : (
                <p className={styles.empty}>The transcript for this video is being prepared. Open it in Solo Tube to watch now.</p>
              )}
              <a className={`btn btn-ghost ${styles.more}`} href={watch}>
                Continue the full transcript in Solo Tube
                <IconArrowRight size={18} />
              </a>
            </section>
          </div>

          <aside className={styles.side} aria-label="About this lesson">
            <div className={styles.card}>
              <h2 className={styles.cardTitle}>About this lesson</h2>
              <dl className={styles.facts}>
                <div>
                  <dt>Level</dt>
                  <dd>
                    {band ? `${video.cefr} · ${cefrName(video.cefr)}` : '—'}
                    <span className={styles.meter} aria-label={`Difficulty ${formatLevel(video.level)} out of 10`}>
                      {Array.from({ length: 10 }, (_, i) => (
                        <i key={i} className={i < Math.round(video.level) ? styles.on : undefined} />
                      ))}
                    </span>
                  </dd>
                </div>
                <div>
                  <dt>Length</dt>
                  <dd>{formatDuration(video.durationSec)}</dd>
                </div>
                <div>
                  <dt>Channel</dt>
                  <dd>
                    <Link href={`/channels/${video.channel.id}`}>{video.channel.title}</Link>
                  </dd>
                </div>
                {video.publishedAt ? (
                  <div>
                    <dt>Published</dt>
                    <dd>{formatDate(video.publishedAt)}</dd>
                  </div>
                ) : null}
                <div>
                  <dt>Subtitles</dt>
                  <dd>
                    English, <span className="native">Tiếng Việt</span>
                  </dd>
                </div>
              </dl>
              {vt.length > 0 ? (
                <ul className={styles.topics} aria-label="Topics">
                  {vt.map((t) => (
                    <li key={t.slug}>
                      <Link className="chip" href={`/topics/${t.slug}`}>
                        {t.name}
                      </Link>
                    </li>
                  ))}
                </ul>
              ) : null}
              <a className={`btn btn-primary ${styles.open}`} href={watch}>
                Open in Solo Tube
                <IconArrowUpRight size={18} />
              </a>
              <p className={styles.hint}>Free in your browser. Tap any word for its meaning and pronunciation.</p>
            </div>
            <div className={styles.card}>
              <h2 className={styles.cardTitle}>Learn on your phone</h2>
              <StoreBadges t={en.stores} compact />
            </div>
          </aside>
        </div>

        {related.length > 0 ? (
          <section className={styles.related} aria-labelledby="related-title">
            <h2 id="related-title">More videos to learn with</h2>
            <div className={styles.grid}>
              {related.map((v) => (
                <VideoCard key={v.id} video={v} />
              ))}
            </div>
          </section>
        ) : null}
      </article>
    </PageShell>
  );
}
