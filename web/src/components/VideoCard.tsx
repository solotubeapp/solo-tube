import Link from 'next/link';
import { cefrBand, formatDuration } from '@/lib/format';
import { youtubeThumb } from '@/lib/thumbs';
import type { VideoCard as Video } from '@/lib/types';
import styles from './VideoCard.module.css';

/** A video in a grid: links to its SEO page. Thumbnails load straight from i.ytimg.com. */
export function VideoCard({ video, headingLevel = 3 }: { video: Video; headingLevel?: 2 | 3 }) {
  const H = headingLevel === 2 ? 'h2' : 'h3';
  const band = cefrBand(video.cefr);
  return (
    <article className={styles.card}>
      <Link href={`/videos/${video.id}`} className={styles.link}>
        <span className={styles.thumb}>
          <img src={youtubeThumb(video.id, 'hq')} alt="" loading="lazy" decoding="async" width={480} height={270} />
          <span className={styles.duration}>{formatDuration(video.durationSec)}</span>
          {band ? <span className={styles.level}>{video.cefr || band}</span> : null}
        </span>
        <H className={styles.title}>{video.title}</H>
      </Link>
      <p className={styles.meta}>
        <Link href={`/channels/${video.channel.id}`}>{video.channel.title}</Link>
      </p>
    </article>
  );
}
