'use client';

import { Icon } from '@solotube/ui';
import Link from 'next/link';
import { useEffect, useMemo, useState } from 'react';
import { useHref, useT } from '@/i18n';
import { TOPICS } from '@/lib/catalog/topics';
import { loadDict, loadSearchIndex } from '@/lib/data/client';
import type { ChannelSummary, Library } from '@/lib/data/library';
import { fitOf } from '@/lib/level';
import type { SearchIndex } from '@/lib/search/search';
import { toggleIn, toggleWord, type LearnerState } from '@/lib/store/learner';
import { learnerStore, useLearner } from '@/lib/store/store';
import { Avatar } from '@/components/cards/Avatar';
import { ClipCard, VideoCard } from '@/components/cards/Cards';
import { AppShell } from '@/components/shell/AppShell';
import { useToast } from '@/components/ui/Toast';
import { useAudio } from '@/components/watch/WordCard';
import { newWordsFor, shortGloss } from '@/components/watch/watch-logic';
import { channelCefr, channelVideos, firstLine, mergeVocab, sortVideos, type ChannelSort, type ChannelWord } from './channel-logic';
import c from './Channel.module.css';
import { headword } from '@/lib/words/dict';

type Tab = 'videos' | 'clips' | 'words' | 'about';
const TABS: readonly Tab[] = ['videos', 'clips', 'words', 'about'];

/** The channel's words (from its videos' dictionaries) and the subtitle lines for context. */
function useChannelWords(videoIds: readonly string[]) {
  const [words, setWords] = useState<ChannelWord[] | null>(null);
  const [index, setIndex] = useState<SearchIndex | null>(null);
  useEffect(() => {
    let live = true;
    Promise.all(videoIds.map(async (videoId) => ({ videoId, dict: await loadDict(videoId) }))).then((d) => live && setWords(mergeVocab(d)));
    loadSearchIndex().then(
      (i) => live && setIndex(i),
      () => {},
    );
    return () => {
      live = false;
    };
  }, [videoIds]);
  return { words, index };
}

function save(state: LearnerState, w: ChannelWord, index: SearchIndex | null, now: number) {
  const line = firstLine(index, w.videoId, w.lemma);
  return toggleWord(state, { lemma: w.lemma, word: w.lemma, videoId: w.videoId, t: line?.s ?? 0, en: line?.en ?? '', vi: line?.vi ?? '' }, now);
}

export function ChannelView({ channel, library }: { channel: ChannelSummary; library: Library }) {
  const t = useT();
  const href = useHref();
  const toast = useToast();
  const { playing, play } = useAudio();
  const level = useLearner((x) => x.settings.level);
  const following = useLearner((x) => x.follows.includes(channel.id));
  const savedWords = useLearner((x) => x.words);
  const [tab, setTab] = useState<Tab>('videos');
  const [sort, setSort] = useState<ChannelSort>('latest');

  const videos = useMemo(() => channelVideos(library, channel.id), [library, channel.id]);
  const clips = useMemo(() => library.clips.filter((k) => channel.videoIds.includes(k.videoId)), [library.clips, channel.videoIds]);
  const byId = useMemo(() => new Map(library.videos.map((v) => [v.id, v])), [library.videos]);
  const { words, index } = useChannelWords(channel.videoIds);
  const saved = useMemo(() => new Set(savedWords.map((w) => w.lemma)), [savedWords]);
  const cefr = channelCefr(videos);
  const fit = cefr ? fitOf(cefr, level) : null;
  const topics = TOPICS.filter((x) => videos.some((v) => v.topicIds.includes(x.id))).map((x) => t.home.topicNames[x.slug]!);
  const unknown = words ? newWordsFor(words, level, saved, 4) : [];
  const clipsUrl = `${href('/clips')}?channel=${encodeURIComponent(channel.id)}`;

  const follow = () => {
    learnerStore().update((x) => toggleIn(x, 'follows', channel.id));
    toast({ text: following ? t.watch.unfollowed(channel.title) : t.watch.followed(channel.title), icon: 'users' });
  };
  const saveAll = () => {
    let n = 0;
    let full = false;
    learnerStore().update((state) => {
      let s = state;
      for (const w of unknown as ChannelWord[]) {
        const r = save(s, w, index, Date.now());
        if (r.result === 'full') full = true;
        else n++;
        s = r.state;
      }
      return s;
    });
    toast(full && n === 0 ? { text: t.word.fullTitle, icon: 'bookmark' } : { text: t.channel.savedAll(n), icon: 'bookmarkFill' });
  };
  const toggle = (w: ChannelWord) => {
    const { state, result } = save(learnerStore().get(), w, index, Date.now());
    learnerStore().update(() => state);
    toast(
      result === 'full'
        ? { text: t.word.fullTitle, icon: 'bookmark' }
        : { text: result === 'saved' ? t.word.savedToast(w.lemma) : t.word.removedToast(w.lemma), icon: result === 'saved' ? 'bookmarkFill' : 'bookmark' },
    );
  };

  const header = (
    <>
      <div className={c.banner} aria-hidden="true">
        <svg width="100%" height="100%" preserveAspectRatio="none" viewBox="0 0 1000 180">
          <g fill="none" stroke="#FFFFFF" strokeOpacity=".06" strokeWidth="2">
            <circle cx="820" cy="40" r="140" />
            <circle cx="820" cy="40" r="90" />
            <circle cx="820" cy="40" r="40" />
          </g>
          <path d="M0 150 C 300 110 600 170 1000 120" stroke="#21CA59" strokeOpacity=".35" strokeWidth="2" fill="none" />
        </svg>
      </div>
      <div className={c.head}>
        <span className={c.av}>
          <Avatar name={channel.title} src={channel.thumbnailUrl} size={144} />
        </span>
        <div className="grow">
          <h1 className={c.name}>{channel.title}</h1>
          <div className={c.stats}>{t.watch.channelStats(channel.videoIds.length, channel.clipCount)}</div>
          {fit && (
            <div className={c.lv}>
              <span className="lvl">{cefr}</span>
              <span className={`fit fit-${fit}`}>{t.common.fit[fit]}</span>
              {topics.length > 0 && <span className="hide-phone">· {topics.join(', ')}</span>}
            </div>
          )}
          <div className={c.acts}>
            <button type="button" className={`btn ${following ? 'tonal' : 'primary'}`} aria-pressed={following} onClick={follow}>
              {following && <Icon name="check" size={17} />}
              {following ? t.common.following : t.common.follow}
            </button>
            {clips.length > 0 && (
              <Link href={clipsUrl} className="btn tonal">
                <Icon name="playlist" size={17} />
                <span className="hide-phone">{t.channel.playAll}</span>
                <span className="show-phone">{t.channel.playClips}</span>
              </Link>
            )}
          </div>
        </div>
      </div>
    </>
  );

  const learnCard = unknown.length > 0 && (
    <section className={`card ${c.learn}`} aria-label={t.channel.mostUsed}>
      <div className={c.learnHead}>
        <div className="over">{t.channel.learnWith}</div>
        <h2 className={c.learnTitle}>{t.channel.mostUsed}</h2>
      </div>
      <div className={c.learnWords}>
        {unknown.map((w) => (
          <span key={w.lemma} className={c.wchip}>
            <span lang="en">{headword(w.lemma, w.entry)}</span>
            <span className="vi" lang="vi">
              {shortGloss(w.entry.meaning)}
            </span>
          </span>
        ))}
      </div>
      <div className={c.learnAct}>
        <button type="button" className="btn primary" onClick={saveAll}>
          <Icon name="bookmark" size={16} />
          {t.channel.saveAll(unknown.length)}
        </button>
        <span className="cap">{t.channel.saveAllNote}</span>
      </div>
    </section>
  );

  const clipGrid = (list: typeof clips, shelf = false) =>
    list.length > 0 ? (
      <div className={`${c.grid} ${shelf ? c.shelf : c.clipGrid}`}>
        {list.map((k) => (
          <ClipCard key={k.id} clip={k} video={byId.get(k.videoId)!} />
        ))}
      </div>
    ) : (
      <p className={c.empty}>{t.channel.noClips}</p>
    );

  let body;
  if (tab === 'videos') {
    body = (
      <>
        <div className={c.chips} role="toolbar" aria-label={t.channel.sortLabel}>
          {(['latest', 'level', 'oldest'] as const).map((k) => (
            <button key={k} type="button" className="chip" aria-pressed={sort === k} onClick={() => setSort(k)}>
              {t.channel.sorts[k]}
            </button>
          ))}
        </div>
        <div className={c.grid}>
          {sortVideos(videos, sort, level).map((v) => (
            <VideoCard key={v.id} video={v} phone />
          ))}
        </div>
        {clips.length > 0 && (
          <>
            <div className={c.sect}>
              <h2 className="h2 row grow" style={{ gap: 10 }}>
                <Icon name="clips" size={22} />
                {t.channel.clipsFrom(channel.title)}
              </h2>
              {clips.length > 4 && (
                <button type="button" className="btn tonal sm" onClick={() => setTab('clips')}>
                  {t.search.seeAll(clips.length)}
                </button>
              )}
            </div>
            {clipGrid(clips.slice(0, 4), true)}
          </>
        )}
      </>
    );
  } else if (tab === 'clips') {
    body = <div style={{ marginTop: 16 }}>{clipGrid(clips)}</div>;
  } else if (tab === 'words') {
    const list = words ? newWordsFor(words, level, new Set(), 30) : null;
    body = (
      <div className={c.words}>
        <h2 className="h3">{t.channel.wordsTitle}</h2>
        <p className="cap" style={{ marginTop: 4 }}>
          {t.channel.wordsNote}
        </p>
        {!list ? (
          <div className="sk" style={{ height: 240, marginTop: 16 }} />
        ) : list.length === 0 ? (
          <p className={c.empty}>{t.channel.noWords}</p>
        ) : (
          <ul className={c.wordList}>
            {list.map((w) => {
              const on = saved.has(w.lemma);
              return (
                <li key={w.lemma} className={c.wordRow}>
                  {w.entry.audio.us && (
                    <button
                      type="button"
                      className={`ibtn tonal ${playing === w.entry.audio.us ? 'audOn' : ''}`}
                      aria-label={`${t.word.us}: ${w.lemma}`}
                      onClick={() => play(w.entry.audio.us)}
                    >
                      <Icon name="speaker" size={18} />
                    </button>
                  )}
                  <div className="grow">
                    <div lang="en">
                      <b>{headword(w.lemma, w.entry)}</b> <span className="cap">{w.entry.ipaUs}</span>
                    </div>
                    <div className="vi" lang="vi" style={{ fontSize: 14 }}>
                      {w.entry.meaning}
                    </div>
                  </div>
                  <button
                    type="button"
                    className="ibtn"
                    aria-pressed={on}
                    aria-label={`${on ? t.word.remove : t.word.save}: ${w.lemma}`}
                    title={on ? t.word.remove : t.word.save}
                    onClick={() => toggle(w)}
                  >
                    <Icon name={on ? 'bookmarkFill' : 'bookmark'} size={20} />
                  </button>
                </li>
              );
            })}
          </ul>
        )}
      </div>
    );
  } else {
    body = (
      <div className={`card ${c.about}`}>
        <h2 className="h3">{t.channel.aboutTitle(channel.title)}</h2>
        <p className="muted" style={{ marginTop: 8, lineHeight: '22px' }}>
          {t.channel.aboutBody(channel.title)}
        </p>
        <dl className={c.facts}>
          <dt>{t.channel.level}</dt>
          <dd>{cefr || '–'}</dd>
          <dt>{t.channel.topics}</dt>
          <dd>{topics.join(', ') || '–'}</dd>
        </dl>
        <a className="btn tonal" href={`https://www.youtube.com/channel/${encodeURIComponent(channel.id)}`} target="_blank" rel="noopener noreferrer">
          <Icon name="link" size={16} />
          {t.channel.openYouTube}
        </a>
      </div>
    );
  }

  return (
    <AppShell active="" channels={library.channels}>
      <div className={c.page}>
        {header}
        {learnCard}
        <div className={c.tabs} role="tablist" aria-label={t.channel.sections}>
          {TABS.map((k) => (
            <button
              key={k}
              type="button"
              role="tab"
              id={`ch-tab-${k}`}
              aria-selected={tab === k}
              aria-controls="ch-panel"
              className={c.tab}
              onClick={() => setTab(k)}
            >
              {t.channel.tabs[k]}
            </button>
          ))}
        </div>
        <div id="ch-panel" role="tabpanel" aria-labelledby={`ch-tab-${tab}`}>
          {body}
        </div>
      </div>
    </AppShell>
  );
}
