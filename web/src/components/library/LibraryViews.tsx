'use client';

import { Icon } from '@solotube/ui';
import Link from 'next/link';
import { useState, useSyncExternalStore, type ReactNode } from 'react';
import { useHref, useLocale, useT } from '@/i18n';
import type { Library } from '@/lib/data/library';
import { useClock } from '@/lib/hooks/use-clock';
import { dueCount, toggleIn, type LearnerState } from '@/lib/store/learner';
import { learnerStore, noSubscribe, useLearner } from '@/lib/store/store';
import { Avatar } from '@/components/cards/Avatar';
import { ClipCard, VideoCard } from '@/components/cards/Cards';
import { AppShell, type NavKey } from '@/components/shell/AppShell';
import { Dialog } from '@/components/ui/Dialog';
import { useToast } from '@/components/ui/Toast';
import { clearHistory, followed, forget, historyGroups, savedItems, type HistoryDay } from './library-logic';
import x from './Library.module.css';

const onClient = () => true;
const onServer = () => false;
const selectState = (s: LearnerState) => s;

/**
 * The frame of the library pages. Their content is this browser's own, so it is drawn
 * after hydration (a skeleton before), never an empty state that flips to a full one.
 */
function Page({ active, library, title, actions, children }: { active: NavKey; library: Library; title: string; actions?: ReactNode; children: ReactNode }) {
  const t = useT();
  const ready = useSyncExternalStore(noSubscribe, onClient, onServer);
  return (
    <AppShell active={active} channels={library.channels}>
      <div className={x.page}>
        <div className={x.head}>
          <h1 className={x.h1}>{title}</h1>
          {ready && actions}
        </div>
        <p className={`cap ${x.local}`}>{t.library.local}</p>
        {ready ? children : <div className={`sk ${x.skel}`} role="status" aria-label={t.common.loading} />}
      </div>
    </AppShell>
  );
}

function Empty({ icon, text, children }: { icon: 'history' | 'bookmark' | 'users' | 'clips'; text: string; children?: ReactNode }) {
  return (
    <div className={`card ${x.empty}`}>
      <span className={x.emptyIc}>
        <Icon name={icon} size={28} />
      </span>
      <p className="muted">{text}</p>
      {children}
    </div>
  );
}

function useDayLabel() {
  const t = useT();
  const locale = useLocale();
  return (day: HistoryDay) =>
    day === 'today'
      ? t.library.today
      : day === 'yesterday'
        ? t.library.yesterday
        : new Intl.DateTimeFormat(locale === 'vi' ? 'vi-VN' : 'en-US', { weekday: 'long', month: 'long', day: 'numeric' }).format(new Date(`${day}T12:00:00`));
}

/** History: watched videos by day, each removable, and Clear history. */
export function HistoryView({ library }: { library: Library }) {
  const t = useT();
  const [confirm, setConfirm] = useState(false);
  const progress = useLearner((s) => s.progress);
  const toast = useToast();
  const groups = historyGroups(progress, library.videos, useClock());
  const label = useDayLabel();
  const href = useHref();
  return (
    <Page
      active="history"
      library={library}
      title={t.library.history}
      actions={
        groups.length > 0 && (
          <button type="button" className="btn ghost" onClick={() => setConfirm(true)}>
            <Icon name="trash" size={18} />
            {t.library.clearHistory}
          </button>
        )
      }
    >
      {groups.length === 0 ? (
        <Empty icon="history" text={t.library.historyEmpty}>
          <Link href={href('/')} className="btn primary">
            {t.library.browse}
          </Link>
        </Empty>
      ) : (
        groups.map((g) => (
          <section key={g.day} className={x.section}>
            <h2 className="h2">{label(g.day)}</h2>
            <div className={x.grid}>
              {g.items.map((it) => (
                <div key={it.video.id} className={x.item}>
                  <VideoCard video={it.video} progress={it.progress < 1 ? it.progress : undefined} />
                  <button
                    type="button"
                    className={`ibtn s ${x.remove}`}
                    aria-label={t.library.remove(it.video.title)}
                    title={t.library.remove(it.video.title)}
                    onClick={() => learnerStore().update((s) => forget(s, it.video.id))}
                  >
                    <Icon name="x" size={18} />
                  </button>
                </div>
              ))}
            </div>
          </section>
        ))
      )}
      {confirm && (
        <Confirm
          title={t.library.clearTitle}
          body={t.library.clearBody}
          action={t.library.clear}
          onCancel={() => setConfirm(false)}
          onConfirm={() => {
            learnerStore().update(clearHistory);
            setConfirm(false);
            toast({ text: t.library.cleared, icon: 'trash' });
          }}
        />
      )}
    </Page>
  );
}

export function Confirm({
  title,
  body,
  action,
  onCancel,
  onConfirm,
}: {
  title: string;
  body: string;
  action: string;
  onCancel: () => void;
  onConfirm: () => void;
}) {
  const t = useT();
  return (
    <Dialog label={title} onClose={onCancel} sheetOnPhone>
      <h2 className="h2">{title}</h2>
      <p className="muted" style={{ marginTop: 6 }}>
        {body}
      </p>
      <div className="row" style={{ gap: 8, marginTop: 20, justifyContent: 'flex-end' }}>
        <button type="button" className="btn tonal" data-autofocus onClick={onCancel}>
          {t.library.cancel}
        </button>
        <button type="button" className="btn primary" onClick={onConfirm}>
          {action}
        </button>
      </div>
    </Dialog>
  );
}

type SavedTab = 'clips' | 'videos';

/** Saved: clips and videos, each with Remove (and Undo). */
export function SavedView({ library }: { library: Library }) {
  const t = useT();
  const href = useHref();
  const toast = useToast();
  const s = useLearner(selectState);
  // The tabs are drawn after hydration only, so reading the address here can't mismatch.
  const [tab, setTab] = useState<SavedTab>(() =>
    typeof window !== 'undefined' && new URLSearchParams(window.location.search).get('tab') === 'videos' ? 'videos' : 'clips',
  );
  const pick = (k: SavedTab) => {
    setTab(k);
    window.history.replaceState(window.history.state, '', k === 'videos' ? '?tab=videos' : window.location.pathname);
  };
  const { clips, videos } = savedItems(s, library);
  const unsave = (key: 'savedClips' | 'savedVideos', id: string) => {
    const before = learnerStore().get()[key];
    learnerStore().update((st) => toggleIn(st, key, id));
    toast({
      text: t.library.removed,
      icon: 'bookmark',
      action: { label: t.library.undo, run: () => learnerStore().update((st) => ({ ...st, [key]: before })) },
    });
  };
  const removeBtn = (key: 'savedClips' | 'savedVideos', id: string, title: string) => (
    <button type="button" className={`ibtn s ${x.remove}`} aria-label={t.library.unsave(title)} title={t.library.unsave(title)} onClick={() => unsave(key, id)}>
      <Icon name="bookmarkFill" size={18} />
    </button>
  );
  return (
    <Page active="saved" library={library} title={t.library.saved}>
      <div className={x.tabs} role="group" aria-label={t.library.saved}>
        {(['clips', 'videos'] as const).map((k) => (
          <button key={k} type="button" className="chip" aria-pressed={tab === k} onClick={() => pick(k)}>
            {k === 'clips' ? t.library.clipsTab(clips.length) : t.library.videosTab(videos.length)}
          </button>
        ))}
      </div>
      {tab === 'clips' ? (
        clips.length === 0 ? (
          <Empty icon="clips" text={t.library.savedEmptyClips}>
            <Link href={href('/clips')} className="btn primary">
              {t.library.findClips}
            </Link>
          </Empty>
        ) : (
          <div className={x.grid}>
            {clips.map(({ clip, video }) => (
              <div key={clip.id} className={x.item}>
                <ClipCard clip={clip} video={video} />
                {removeBtn('savedClips', clip.id, clip.title)}
              </div>
            ))}
          </div>
        )
      ) : videos.length === 0 ? (
        <Empty icon="bookmark" text={t.library.savedEmptyVideos}>
          <Link href={href('/')} className="btn primary">
            {t.library.browse}
          </Link>
        </Empty>
      ) : (
        <div className={x.grid}>
          {videos.map((v) => (
            <div key={v.id} className={x.item}>
              <VideoCard video={v} />
              {removeBtn('savedVideos', v.id, v.title)}
            </div>
          ))}
        </div>
      )}
    </Page>
  );
}

/** Following: the channels (each can be unfollowed) and their newest videos. */
export function FollowingView({ library }: { library: Library }) {
  const t = useT();
  const href = useHref();
  const follows = useLearner((s) => s.follows);
  const { channels, latest } = followed({ follows }, library);
  return (
    <Page active="following" library={library} title={t.library.following}>
      {channels.length === 0 ? (
        <Empty icon="users" text={t.library.followingEmpty}>
          <Link href={href('/')} className="btn primary">
            {t.library.browse}
          </Link>
        </Empty>
      ) : (
        <>
          <ul className={x.channels}>
            {channels.map((c) => (
              <li key={c.id} className={x.channel}>
                <Link href={href(`/channel/${c.id}`)} className={x.chLink}>
                  <Avatar name={c.title} src={c.thumbnailUrl} size={56} />
                  <span className={x.chName}>{c.title}</span>
                  <span className="cap">{t.library.videos(c.videoIds.length)}</span>
                </Link>
                <button type="button" className="btn tonal sm" aria-pressed="true" onClick={() => learnerStore().update((s) => toggleIn(s, 'follows', c.id))}>
                  {t.common.following}
                </button>
              </li>
            ))}
          </ul>
          <section className={x.section}>
            <h2 className="h2">{t.library.latest}</h2>
            <div className={x.grid}>
              {latest.map((v) => (
                <VideoCard key={v.id} video={v} />
              ))}
            </div>
          </section>
        </>
      )}
    </Page>
  );
}

/** One shelf of the Library page: a title, View all, and a few cards (or a line saying it's empty). */
function Shelf({ title, to, empty, count, children }: { title: string; to: string; empty: string; count: number; children: ReactNode }) {
  const t = useT();
  const href = useHref();
  return (
    <section className={x.section}>
      <div className={x.shelfHead}>
        <h2 className="h2">
          <Link href={href(to)} className="hit">
            {title}
          </Link>
        </h2>
        {count > 0 && (
          <Link href={href(to)} className="btn ghost sm">
            {t.common.viewAll}
          </Link>
        )}
      </div>
      {count === 0 ? <p className="muted">{empty}</p> : <div className={`${x.grid} ${x.shelf}`}>{children}</div>}
    </section>
  );
}

/** Library: words, history, saved clips and videos, and channels, on one page (the phone tab). */
export function LibraryView({ library }: { library: Library }) {
  const t = useT();
  const href = useHref();
  const s = useLearner(selectState);
  const now = useClock();
  const history = historyGroups(s.progress, library.videos, now).flatMap((g) => g.items);
  const { clips, videos } = savedItems(s, library);
  const { channels } = followed(s, library);
  return (
    <Page active="library" library={library} title={t.library.title}>
      <Link href={href('/words')} className={`card ${x.words}`}>
        <span className={x.wordsIc}>
          <Icon name="words" size={22} />
        </span>
        <span className="grow">
          <b>{t.library.words}</b>
          <span className="cap">{t.library.wordsLine(s.words.length, dueCount(s, now))}</span>
        </span>
        <Icon name="chevRight" size={20} />
      </Link>
      <Shelf title={t.library.history} to="/history" empty={t.library.historyEmpty} count={history.length}>
        {history.slice(0, 4).map((it) => (
          <VideoCard key={it.video.id} video={it.video} progress={it.progress < 1 ? it.progress : undefined} />
        ))}
      </Shelf>
      <Shelf title={t.library.savedClips} to="/saved" empty={t.library.savedEmptyClips} count={clips.length}>
        {clips.slice(0, 4).map(({ clip, video }) => (
          <ClipCard key={clip.id} clip={clip} video={video} />
        ))}
      </Shelf>
      <Shelf title={t.library.savedVideos} to="/saved?tab=videos" empty={t.library.savedEmptyVideos} count={videos.length}>
        {videos.slice(0, 4).map((v) => (
          <VideoCard key={v.id} video={v} />
        ))}
      </Shelf>
      <section className={x.section}>
        <div className={x.shelfHead}>
          <h2 className="h2">
            <Link href={href('/following')}>{t.library.following}</Link>
          </h2>
        </div>
        {channels.length === 0 ? (
          <p className="muted">{t.library.followingEmpty}</p>
        ) : (
          <ul className={x.chRow}>
            {channels.map((c) => (
              <li key={c.id}>
                <Link href={href(`/channel/${c.id}`)} className={x.chLink}>
                  <Avatar name={c.title} src={c.thumbnailUrl} size={56} />
                  <span className={x.chName}>{c.title}</span>
                </Link>
              </li>
            ))}
          </ul>
        )}
      </section>
    </Page>
  );
}
