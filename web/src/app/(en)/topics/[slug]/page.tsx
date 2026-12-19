import type { Metadata } from 'next';
import Link from 'next/link';
import { notFound } from 'next/navigation';
import { Breadcrumbs } from '@/components/Breadcrumbs';
import styles from '@/components/CatalogPage.module.css';
import { IconArrowUpRight } from '@/components/Icons';
import { PageShell } from '@/components/PageShell';
import { VideoCard } from '@/components/VideoCard';
import { getTopic, getTopics } from '@/lib/catalog';
import { config } from '@/lib/config';
import { cefrRange } from '@/lib/format';
import { breadcrumbJsonLd, itemListJsonLd, jsonLd } from '@/lib/seo';
import { TOPICS } from '@/lib/topics';

export const revalidate = 3600;

type Props = { params: Promise<{ slug: string }> };

export function generateStaticParams() {
  return TOPICS.map((t) => ({ slug: t.slug }));
}

export async function generateMetadata({ params }: Props): Promise<Metadata> {
  const { slug } = await params;
  const page = await getTopic(slug);
  if (!page) return { title: 'Topic not found', robots: { index: false } };
  const title = `Learn English with ${page.topic.name} videos`;
  const description = `Watch ${page.topic.name} videos from YouTube with English and Vietnamese subtitles. Tap any word to translate it, save it as a flashcard and practise with dictation.`;
  return {
    title,
    description,
    alternates: { canonical: `/topics/${page.topic.slug}` },
    openGraph: { title, description, url: `/topics/${page.topic.slug}` },
    twitter: { title, description },
  };
}

export default async function TopicPage({ params }: Props) {
  const { slug } = await params;
  const [page, topics] = await Promise.all([getTopic(slug), getTopics()]);
  if (!page) notFound();
  const { topic, videos } = page;
  const range = cefrRange(videos.map((v) => v.cefr));
  const crumbs = [
    { name: 'Home', path: '/' },
    { name: topic.name, path: `/topics/${topic.slug}` },
  ];
  return (
    <PageShell>
      <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: jsonLd(breadcrumbJsonLd(crumbs)) }} />
      <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: jsonLd(itemListJsonLd(`${topic.name} videos`, videos)) }} />
      <div className={`container ${styles.page}`}>
        <Breadcrumbs items={crumbs} />
        <header className={`${styles.hero} ${styles.heroNoAvatar}`}>
          <div className={styles.heading}>
            <p className={styles.eyebrow}>Topic</p>
            <h1 className={styles.title}>Learn English with {topic.name} videos</h1>
            <p className={styles.desc}>
              Real YouTube videos about {topic.name}, with every line in English and Vietnamese. Tap a word to hear it and see what it means.
            </p>
            {videos.length > 0 ? (
              <ul className={styles.stats}>
                <li>
                  <b>{videos.length}</b> video{videos.length === 1 ? '' : 's'}
                </li>
                {range ? (
                  <li>
                    Level <b>{range}</b>
                  </li>
                ) : null}
              </ul>
            ) : null}
          </div>
          <div className={styles.actions}>
            <a className="btn btn-primary" href={config.appBase}>
              Open Solo Tube
              <IconArrowUpRight size={18} />
            </a>
          </div>
        </header>

        <nav aria-label="Topics">
          <ul className={styles.topics}>
            {topics.map((t) => (
              <li key={t.slug}>
                <Link className="chip" href={`/topics/${t.slug}`} aria-current={t.slug === topic.slug ? 'page' : undefined}>
                  {t.name}
                </Link>
              </li>
            ))}
          </ul>
        </nav>

        {videos.length > 0 ? (
          <div className={styles.grid}>
            {videos.map((v) => (
              <VideoCard key={v.id} video={v} />
            ))}
          </div>
        ) : (
          <div className={styles.empty}>
            <p>No {topic.name} videos yet. New videos are added every day.</p>
            <a className="btn btn-ghost" href={config.appBase}>
              Browse all videos in Solo Tube
            </a>
          </div>
        )}
      </div>
    </PageShell>
  );
}
