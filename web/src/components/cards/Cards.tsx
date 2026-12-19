'use client';

import { Icon } from '@solotube/ui';
import Link from 'next/link';
import { useHref, useT } from '@/i18n';
import type { Clip } from '@/lib/catalog/clips';
import { formatDuration } from '@/lib/catalog/format';
import { youtubeThumb } from '@/lib/catalog/thumbs';
import type { VideoCard as Video } from '@/lib/catalog/types';
import { fitOf } from '@/lib/level';
import { useLearner } from '@/lib/store/store';
import { Avatar, useImageFailed } from './Avatar';
import c from './Cards.module.css';

/** YouTube thumbnail (linked from i.ytimg.com, never re-hosted); a dark frame if it can't load. */
export function Thumb({ videoId, className = '' }: { videoId: string; className?: string }) {
  const { failed, onError, onMount } = useImageFailed();
  return (
    <div className={`thumb ${c.thumb} ${className}`}>
      {!failed && (
        <img
          ref={onMount}
          className={c.img}
          src={youtubeThumb(videoId)}
          alt=""
          loading="lazy"
          decoding="async"
          referrerPolicy="no-referrer"
          onError={onError}
        />
      )}
    </div>
  );
}

export function FitText({ cefr }: { cefr: string }) {
  const t = useT();
  const level = useLearner((s) => s.settings.level);
  const f = fitOf(cefr, level);
  return <span className={`fit fit-${f}`}>{t.common.fit[f]}</span>;
}

const shortTitle = (title: string) => title.split(' | ')[0]!.split(' - ')[0]!;

/** Video card: thumbnail with CEFR and length, channel avatar, title, channel, level fit. */
export function VideoCard({ video, progress, phone = false }: { video: Video; progress?: number; phone?: boolean }) {
  const t = useT();
  const href = useHref();
  const url = href(`/watch/${video.id}`);
  return (
    <div className={phone ? c.phoneCard : ''}>
      <Link href={url} className={c.thumbLink} aria-label={video.title} tabIndex={-1}>
        <Thumb videoId={video.id} />
        <span className="tbadge tl">{video.cefr}</span>
        <span className="tbadge br">{formatDuration(video.durationSec)}</span>
        {progress !== undefined && (
          <span className="tprog" aria-hidden="true">
            <i style={{ width: `${Math.round(progress * 100)}%` }} />
          </span>
        )}
      </Link>
      <div className={c.meta}>
        <Link href={href(`/channel/${video.channel.id}`)} aria-label={video.channel.title} tabIndex={-1}>
          <Avatar name={video.channel.title} src={video.channel.thumbnailUrl} />
        </Link>
        <div className="grow">
          <Link href={url} className={`${c.tt} clamp2`}>
            {video.title}
          </Link>
          <Link href={href(`/channel/${video.channel.id}`)} className={`${c.sub} clamp1`} style={{ display: 'block' }}>
            {video.channel.title}
          </Link>
          <div className={c.tags}>
            <FitText cefr={video.cefr} />
            <span>· {progress !== undefined ? t.common.left(Math.max(1, Math.round((1 - progress) * 100))) : video.publishedAt.slice(0, 4)}</span>
          </div>
        </div>
      </div>
    </div>
  );
}

/** Clip card: same anatomy as a video card, with the CLIP badge and "Channel · from …". */
export function ClipCard({ clip, video }: { clip: Clip; video: Video }) {
  const t = useT();
  const href = useHref();
  const url = href(`/clips/${clip.id}`);
  return (
    <div>
      <Link href={url} className={c.thumbLink} aria-label={clip.title} tabIndex={-1}>
        <Thumb videoId={video.id} />
        <span className="tbadge tl">{clip.cefr || video.cefr}</span>
        <span className="tbadge bl">
          <Icon name="clips" size={13} />
          {t.common.clip}
        </span>
        <span className="tbadge br">{formatDuration(clip.end - clip.start)}</span>
      </Link>
      <div className={c.meta}>
        <Avatar name={video.channel.title} src={video.channel.thumbnailUrl} />
        <div className="grow">
          <Link href={url} className={`${c.tt} clamp2`}>
            {clip.title}
          </Link>
          <div className={`${c.sub} clamp1`}>
            {video.channel.title} · {t.common.from} “{shortTitle(video.title)}”
          </div>
          <div className={c.tags}>
            <FitText cefr={clip.cefr || video.cefr} />
          </div>
        </div>
      </div>
    </div>
  );
}

/** Compact row for Up next and side lists: small thumbnail, title, channel, fit. */
export function CompactItem({
  video,
  clip,
  note,
  className = '',
  onSelect,
}: {
  video: Video;
  clip?: Clip;
  note?: string;
  className?: string;
  /** Opens the item in place (Clips' queue) instead of following the link; new-tab clicks still follow it. */
  onSelect?: () => void;
}) {
  const t = useT();
  const href = useHref();
  return (
    <Link
      href={href(clip ? `/clips/${clip.id}` : `/watch/${video.id}`)}
      className={`${c.cv} ${className}`}
      onClick={
        onSelect &&
        ((e) => {
          if (e.metaKey || e.ctrlKey || e.shiftKey || e.button !== 0) return;
          e.preventDefault();
          onSelect();
        })
      }
    >
      <div className={`${c.cvThumb} ${c.small}`}>
        <Thumb videoId={video.id} />
        <span className="tbadge tl">{clip?.cefr || video.cefr}</span>
        {clip && (
          <span className="tbadge bl">
            <Icon name="clips" size={12} />
            {t.common.clip}
          </span>
        )}
        <span className="tbadge br">{formatDuration(clip ? clip.end - clip.start : video.durationSec)}</span>
      </div>
      <div className="grow">
        <div className={`${c.tt} clamp2`}>{clip ? clip.title : video.title}</div>
        <div className={c.sub}>{video.channel.title}</div>
        <div className={c.tags}>
          <FitText cefr={clip?.cefr || video.cefr} />
          {note && <span>· {note}</span>}
        </div>
      </div>
    </Link>
  );
}
