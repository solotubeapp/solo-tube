import type { Metadata } from 'next';
import Link from 'next/link';
import { notFound } from 'next/navigation';
import { Breadcrumbs } from '@/components/Breadcrumbs';
import styles from '@/components/CatalogPage.module.css';
import { IconArrowUpRight } from '@/components/Icons';
import { PageShell } from '@/components/PageShell';
import { VideoCard } from '@/components/VideoCard';
import { catalog, getChannel, getTopics } from '@/lib/catalog';
import { appChannelUrl } from '@/lib/config';
import { cefrRange, truncate } from '@/lib/format';
import { breadcrumbJsonLd, itemListJsonLd, jsonLd } from '@/lib/seo';
import { topicById } from '@/lib/topics';

export const revalidate = 3600;

type Props = { params: Promise<{ id: string }> };

export async function generateStaticParams() {
  if (catalog().kind !== 'static') return [];
  const data = await catalog().sitemap();
  return data.channels.map((c) => ({ id: c.id }));
}

function describe(title: string, count: number, range: string): string {
  return `Learn English with ${count} ${title} video${count === 1 ? '' : 's'}${range ? ` (${range})` : ''}, with English and Vietnamese subtitles, tap-to-translate words, flashcards and dictation.`;
}

export async function generateMetadata({ params }: Props): Promise<Metadata> {
  const { id } = await params;
  const page = await getChannel(id);
  if (!page) return { title: 'Channel not found', robots: { index: false } };
  const { channel, videos } = page;
  const title = `Learn English with ${channel.title}`;
  const description = describe(channel.title, Math.max(channel.videoCount, videos.length), cefrRange(videos.map((v) => v.cefr)));
  return {
    title,
    description,
    alternates: { canonical: `/channels/${channel.id}` },
    openGraph: {
      title,
      description,
      url: `/channels/${channel.id}`,
      ...(channel.thumbnailUrl ? { images: [{ url: channel.thumbnailUrl, width: 240, height: 240, alt: channel.title }] } : {}),
    },
    twitter: { card: 'summary', title, description },
  };
}

export default async function ChannelPage({ params }: Props) {
  const { id } = await params;
  const [page, topics] = await Promise.all([getChannel(id), getTopics()]);
  if (!page) notFound();
  const { channel, videos } = page;
  const count = Math.max(channel.videoCount, videos.length);
  const range = cefrRange(videos.map((v) => v.cefr));
  const topic = channel.topicId !== null ? topicById(channel.topicId, topics) : undefined;
  const crumbs = [
    { name: 'Home', path: '/' },
    ...(topic ? [{ name: topic.name, path: `/topics/${topic.slug}` }] : []),
    { name: channel.title, path: `/channels/${channel.id}` },
  ];
  return (
    <PageShell>
      <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: jsonLd(breadcrumbJsonLd(crumbs)) }} />
      <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: jsonLd(itemListJsonLd(`${channel.title} videos`, videos)) }} />
      <div className={`container ${styles.page}`}>
        <Breadcrumbs items={crumbs} />
        <header className={styles.hero}>
          <span className={styles.avatar} aria-hidden="true">
            {channel.title.slice(0, 1).toUpperCase()}
            {channel.thumbnailUrl ? <img src={channel.thumbnailUrl} alt="" width={88} height={88} referrerPolicy="no-referrer" /> : null}
          </span>
          <div className={styles.heading}>
            <p className={styles.eyebrow}>Channel</p>
            <h1 className={styles.title}>Learn English with {channel.title}</h1>
            <ul className={styles.stats}>
              <li>
                <b>{count}</b> video{count === 1 ? '' : 's'}
              </li>
              {range ? (
                <li>
                  Level <b>{range}</b>
                </li>
              ) : null}
              {topic ? (
                <li>
                  <Link href={`/topics/${topic.slug}`}>{topic.name}</Link>
                </li>
              ) : null}
            </ul>
            {channel.description ? <p className={styles.desc}>{truncate(channel.description, 320)}</p> : null}
          </div>
          <div className={styles.actions}>
            <a className="btn btn-primary" href={appChannelUrl(channel.id)}>
              Open in Solo Tube
              <IconArrowUpRight size={18} />
            </a>
          </div>
        </header>

        <section aria-labelledby="videos-title" className={styles.list}>
          <div className={styles.listHead}>
            <h2 id="videos-title">Latest videos</h2>
            <p>With English and Vietnamese subtitles</p>
          </div>
          {videos.length > 0 ? (
            <div className={styles.grid}>
              {videos.map((v) => (
                <VideoCard key={v.id} video={v} />
              ))}
            </div>
          ) : (
            <p className={styles.empty}>New videos from this channel are on their way.</p>
          )}
        </section>
      </div>
    </PageShell>
  );
}
