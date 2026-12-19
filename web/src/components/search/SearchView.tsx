'use client';

import { Rich } from '@/components/ui/Rich';
import { Icon, Logo } from '@solotube/ui';
import Link from 'next/link';
import { useSearchParams } from 'next/navigation';
import { useEffect, useMemo, useState } from 'react';
import { posLabel, useHref, useT } from '@/i18n';
import type { Clip } from '@/lib/catalog/clips';
import { formatDuration } from '@/lib/catalog/format';
import { TOPICS } from '@/lib/catalog/topics';
import { loadDict, loadExplains, loadSearchIndex } from '@/lib/data/client';
import type { ChannelSummary, Library } from '@/lib/data/library';
import { stamp } from '@/lib/player/rules';
import {
  didYouMean,
  highlight,
  searchLibrary,
  tryTerms,
  type LengthFilter,
  type LevelFilter,
  type SearchIndex,
  type SearchType,
  type SortBy,
  type VideoHit,
  type WordHit,
} from '@/lib/search/search';
import { FREE, isSaved, spendAiExplain, toggleIn, toggleWord } from '@/lib/store/learner';
import { learnerStore, useLearner } from '@/lib/store/store';
import { headword, lookup, type Dict } from '@/lib/words/dict';
import type { Explain } from '@/lib/words/explain';
import { curly } from '@/lib/words/tokenize';
import { Avatar } from '@/components/cards/Avatar';
import { ClipCard, FitText, Thumb, VideoCard } from '@/components/cards/Cards';
import { recommended } from '@/components/home/home-logic';
import { AppShell } from '@/components/shell/AppShell';
import { MenuChip } from '@/components/ui/Menu';
import { useToast } from '@/components/ui/Toast';
import { useAudio } from '@/components/watch/WordCard';
import s from './Search.module.css';

const TYPES: readonly SearchType[] = ['all', 'videos', 'clips', 'channels', 'words'];

type Load = { state: 'loading' } | { state: 'failed' } | { state: 'ready'; index: SearchIndex };

function useSearchIndex(): [Load, () => void] {
  const [load, setLoad] = useState<Load>({ state: 'loading' });
  const [attempt, setAttempt] = useState(0);
  useEffect(() => {
    let live = true;
    loadSearchIndex().then(
      (index) => live && setLoad({ state: 'ready', index }),
      () => live && setLoad({ state: 'failed' }),
    );
    return () => {
      live = false;
    };
  }, [attempt]);
  return [
    load,
    () => {
      setLoad({ state: 'loading' });
      setAttempt((n) => n + 1);
    },
  ];
}

/** Text with the query's words marked. */
function Marked({ text, terms, forms }: { text: string; terms: readonly string[]; forms: Record<string, string> }) {
  return (
    <>
      {highlight(curly(text), terms, forms).map((p, i) =>
        p.hit ? (
          <mark key={i} className="hl">
            {p.text}
          </mark>
        ) : (
          p.text
        ),
      )}
    </>
  );
}

/** The word itself: pronunciation, Vietnamese meaning, tip, Save word, AI explain on a line that says it. */
function WordResult({ hit, line }: { hit: WordHit; line: VideoHit['line'] & { videoId: string } }) {
  const t = useT();
  const toast = useToast();
  const { playing, play } = useAudio();
  const [dict, setDict] = useState<Dict | null>(null);
  const [ai, setAi] = useState<'off' | 'loading' | 'spent' | Explain | null>('off');
  const saved = useLearner((x) => isSaved(x, hit.lemma));
  const aiUsed = useLearner((x) => x.aiUsed);

  useEffect(() => {
    let live = true;
    loadDict(hit.videoId).then((d) => live && setDict(d));
    return () => {
      live = false;
    };
  }, [hit.videoId]);

  const e = dict ? lookup(dict, hit.lemma) : null;
  const save = () => {
    const { state, result } = toggleWord(
      learnerStore().get(),
      { lemma: hit.lemma, word: hit.lemma, videoId: line.videoId, t: line.s, en: line.en, vi: line.vi },
      Date.now(),
    );
    learnerStore().update(() => state);
    toast(
      result === 'full'
        ? { text: t.word.fullTitle, icon: 'bookmark' }
        : { text: result === 'saved' ? t.word.savedToast(hit.lemma) : t.word.removedToast(hit.lemma), icon: result === 'saved' ? 'bookmarkFill' : 'bookmark' },
    );
  };
  const explain = () => {
    const { state, ok } = spendAiExplain(learnerStore().get());
    if (!ok) return setAi('spent');
    learnerStore().update(() => state);
    setAi('loading');
    loadExplains(line.videoId).then(
      (m) => setAi(m.get(line.i) ?? null),
      () => setAi(null),
    );
  };

  return (
    <section className={`card ${s.word}`} aria-label={t.word.card(hit.lemma)}>
      <span className={s.wordIc}>
        <Icon name="words" size={28} />
      </span>
      <div className="grow">
        <div className={`row ${s.wordHead}`}>
          <h2 className={s.wordName} lang="en">
            {e ? headword(e.lemma, e) : hit.lemma}
          </h2>
          {e?.pos && <span className="cap">{posLabel(t.words.pos, e.pos)}</span>}
          {e?.audio.us && (
            <button type="button" className={`aud ${playing === e.audio.us ? 'audOn' : ''}`} aria-label={t.word.us} onClick={() => play(e.audio.us)}>
              <Icon name="speaker" size={15} />
              <b>US</b>
              {e.ipaUs}
            </button>
          )}
          {e?.audio.usSlow && (
            <button
              type="button"
              className={`aud ${playing === e.audio.usSlow ? 'audOn' : ''}`}
              aria-label={t.word.slowLabel}
              onClick={() => play(e.audio.usSlow)}
            >
              <Icon name="speaker" size={15} />
              {t.word.slow}
            </button>
          )}
        </div>
        {e ? (
          <div className={`row ${s.wordVi}`}>
            <span className="vi" style={{ fontSize: 17, fontWeight: 600 }}>
              {e.meaning}
            </span>
            {/* Its own line when it wraps: no separator left hanging at a line end. */}
            {e.tip && (
              <span className={`vi ${s.tip}`} style={{ fontSize: 14 }}>
                {e.tip}
              </span>
            )}
          </div>
        ) : (
          dict && <div className="cap">{t.word.notInDict}</div>
        )}
        <div className="cap" style={{ marginTop: 6 }}>
          {t.search.heard(hit.videos, hit.clips)}
        </div>
        {ai !== 'off' && (
          <div className={s.ai} lang="vi" aria-live="polite">
            <div className="row" style={{ gap: 8, fontWeight: 700 }}>
              <Icon name="sparkle" size={16} />
              {t.ai.title}
              <span className="cap" lang="en">
                “{curly(line.en)}”
              </span>
            </div>
            {ai === 'loading' ? (
              <div className="sk" style={{ height: 48, marginTop: 8 }} />
            ) : ai === 'spent' ? (
              <p className="cap">{t.ai.limit}</p>
            ) : ai === null ? (
              <p className="cap">{t.ai.missing}</p>
            ) : (
              <>
                <p>
                  <Rich text={ai.meaning} />
                </p>
                {ai.tip && (
                  <p className="vi">
                    <Rich text={ai.tip} />
                  </p>
                )}
                <p className="cap">{t.ai.left(Math.max(0, FREE.aiExplains - aiUsed), FREE.aiExplains)}</p>
              </>
            )}
          </div>
        )}
      </div>
      <div className={s.wordActs}>
        <button type="button" className="btn tonal" onClick={explain} disabled={ai !== 'off'}>
          <Icon name="sparkle" size={17} />
          {t.word.ai}
        </button>
        <button type="button" className={`btn ${saved ? 'tonal' : 'primary'}`} aria-pressed={saved} onClick={save}>
          <Icon name={saved ? 'bookmarkFill' : 'bookmark'} size={17} />
          {saved ? t.word.saved : t.word.save}
        </button>
      </div>
    </section>
  );
}

function ChannelResult({ channel, cefr }: { channel: ChannelSummary; cefr: string }) {
  const t = useT();
  const href = useHref();
  const following = useLearner((x) => x.follows.includes(channel.id));
  return (
    <div className={s.channel}>
      <Link href={href(`/channel/${channel.id}`)} tabIndex={-1} aria-hidden="true" className={s.chAv}>
        <Avatar name={channel.title} src={channel.thumbnailUrl} size={96} />
      </Link>
      <div className="grow">
        <Link href={href(`/channel/${channel.id}`)} className={s.chName}>
          {channel.title}
        </Link>
        <div className="cap" style={{ fontSize: 13, marginTop: 4 }}>
          {t.watch.channelStats(channel.videoIds.length, channel.clipCount)}
          {cefr && ` · ${t.search.usually(cefr)}`}
        </div>
      </div>
      <button
        type="button"
        className={`btn sm ${following ? 'tonal' : 'primary'}`}
        aria-pressed={following}
        onClick={() => learnerStore().update((x) => toggleIn(x, 'follows', channel.id))}
      >
        {following ? t.common.following : t.common.follow}
      </button>
    </div>
  );
}

function VideoResult({ hit, terms, forms, topics }: { hit: VideoHit; terms: readonly string[]; forms: Record<string, string>; topics: string }) {
  const t = useT();
  const href = useHref();
  const v = hit.video;
  const url = href(`/watch/${v.id}`);
  return (
    <article className={s.res}>
      <Link href={url} className={s.resThumb} tabIndex={-1} aria-hidden="true">
        <Thumb videoId={v.id} />
        <span className="tbadge tl">{v.cefr}</span>
        <span className="tbadge br">{formatDuration(v.durationSec)}</span>
      </Link>
      <div className="grow">
        <h3 className={s.tt}>
          <Link href={url}>
            <Marked text={v.title} terms={terms} forms={forms} />
          </Link>
        </h3>
        <div className={`row ${s.meta}`}>
          <FitText cefr={v.cefr} />
          <span>
            {v.publishedAt && ` · ${v.publishedAt.slice(0, 4)}`}
            {topics && ` · ${topics}`}
          </span>
        </div>
        <Link href={href(`/channel/${v.channel.id}`)} className={`row ${s.by}`}>
          <Avatar name={v.channel.title} src={v.channel.thumbnailUrl} size={24} />
          <span className="cap" style={{ fontSize: 13 }}>
            {v.channel.title}
          </span>
        </Link>
        {hit.line && (
          <Link href={`${url}?t=${Math.floor(hit.line.s)}`} className={s.snip} aria-label={t.search.playLine(stamp(hit.line.s))}>
            <span className="row" style={{ gap: 8, alignItems: 'flex-start' }}>
              <span className={`lvl ${s.ts}`}>{stamp(hit.line.s)}</span>
              <span lang="en">
                <Marked text={hit.line.en} terms={terms} forms={forms} />
              </span>
            </span>
            {hit.line.vi && (
              <span className={`vi ${s.snipVi}`} lang="vi">
                {hit.line.vi}
              </span>
            )}
          </Link>
        )}
        {hit.count > 0 && (
          <div className="cap" style={{ marginTop: 8 }}>
            {terms.length === 1 ? t.search.said(terms[0]!, hit.count) : t.search.saidAll(hit.count)}
          </div>
        )}
      </div>
    </article>
  );
}

const LEVELS = ['any', 'easy', 'fit', 'challenge'] as const;
const LENGTHS = ['any', 'short', 'medium', 'long'] as const;
const SORTS = ['relevance', 'newest'] as const;
/** A value from the address if it is one we know, else the default (the first). */
const pick = <T extends string>(v: string | null, all: readonly T[]): T => all.find((x) => x === v) ?? all[0]!;

export function SearchView({ library }: { library: Library }) {
  const t = useT();
  const href = useHref();
  const params = useSearchParams();
  const q = (params.get('q') ?? '').trim();
  const level = useLearner((x) => x.settings.level);
  const progress = useLearner((x) => x.progress);
  // Filters live in the address too (?type=videos&level=fit&len=short&sort=newest), so a
  // reload, Back or a shared link keeps them.
  const [type, setTypeState] = useState<SearchType>(() => pick(params.get('type'), TYPES));
  const [levelFilter, setLevelState] = useState<LevelFilter>(() => pick(params.get('level'), LEVELS));
  const [length, setLengthState] = useState<LengthFilter>(() => pick(params.get('len'), LENGTHS));
  const [sort, setSortState] = useState<SortBy>(() => pick(params.get('sort'), SORTS));
  const keep =
    <T extends string>(set: (v: T) => void, key: string, all: readonly T[]) =>
    (v: T) => {
      set(v);
      const u = new URL(window.location.href);
      if (v === all[0]) u.searchParams.delete(key);
      else u.searchParams.set(key, v);
      window.history.replaceState(window.history.state, '', u.pathname + u.search);
    };
  const setType = keep(setTypeState, 'type', TYPES);
  const setLevelFilter = keep(setLevelState, 'level', LEVELS);
  const setLength = keep(setLengthState, 'len', LENGTHS);
  const setSort = keep(setSortState, 'sort', SORTS);
  const clearFilters = () => {
    setType('all');
    setLevelFilter('any');
    setLength('any');
    setSort('relevance');
  };
  const [load, retry] = useSearchIndex();

  const index = load.state === 'ready' ? load.index : null;
  const result = useMemo(
    () => (index ? searchLibrary(library, index, q, { level, levelFilter, length, sort }) : null),
    [library, index, q, level, levelFilter, length, sort],
  );
  const byId = useMemo(() => new Map(library.videos.map((v) => [v.id, v])), [library.videos]);
  const examples = useMemo(() => (index ? tryTerms(library, index) : []), [library, index]);

  useEffect(() => {
    document.title = `${t.search.pageTitle(q)} · Solo Tube`;
  }, [q, t]);

  const show = (k: SearchType) => type === 'all' || type === k;
  const topicsOf = (topicIds: readonly number[]) =>
    TOPICS.filter((x) => topicIds.includes(x.id))
      .map((x) => t.home.topicNames[x.slug])
      .join(', ');
  const cefrOf = (c: ChannelSummary) => byId.get(c.videoIds[0]!)!.cefr;
  const searchHref = (query: string) => `${href('/search')}?q=${encodeURIComponent(query)}`;

  const filters = (
    <div className={s.chips} role="toolbar" aria-label={t.search.filters}>
      {TYPES.map((k) => (
        <button key={k} type="button" className="chip" aria-pressed={type === k} onClick={() => setType(k)}>
          {t.search.types[k]}
        </button>
      ))}
      <span className={s.vsep} aria-hidden="true" />
      <MenuChip
        label={t.search.level[levelFilter]}
        value={levelFilter}
        onChange={setLevelFilter}
        options={LEVELS.map((v) => ({ value: v, label: v === 'any' ? t.search.levelAny : t.search.level[v] }))}
      />
      <MenuChip
        label={t.search.length[length]}
        value={length}
        onChange={setLength}
        options={LENGTHS.map((v) => ({ value: v, label: v === 'any' ? t.search.lengthAny : t.search.length[v] }))}
      />
      <button type="button" className="chip" aria-pressed={sort === 'newest'} onClick={() => setSort(sort === 'relevance' ? 'newest' : 'relevance')}>
        <Icon name="filter" size={16} />
        {t.search.sortLabel(t.search.sort[sort])}
      </button>
    </div>
  );

  let body;
  if (!q) {
    body = (
      <div className="state">
        <Logo size={72} title={null} />
        <h1 className="t">{t.search.startTitle}</h1>
        <p className="d">{t.search.startBody}</p>
        <TryRow terms={examples} searchHref={searchHref} label={t.search.tryLabel} />
      </div>
    );
  } else if (load.state === 'failed') {
    body = (
      <div className="state" role="alert">
        <Icon name="wifiOff" size={48} />
        <p className="d">{t.search.failed}</p>
        <button type="button" className="btn primary" style={{ marginTop: 20 }} onClick={retry}>
          {t.common.retry}
        </button>
      </div>
    );
  } else if (!result) {
    body = (
      <div aria-busy="true" aria-label={t.search.loading}>
        <div className="sk" style={{ height: 120, borderRadius: 16, marginTop: 12 }} />
        <div className="sk" style={{ height: 200, borderRadius: 16, marginTop: 24 }} />
      </div>
    );
  } else if (result.videos.length === 0 && result.channels.length === 0 && !result.word) {
    const fix = didYouMean(library, index!, q);
    const recs = recommended(library.videos, level, new Set(Object.keys(progress))).slice(0, 4);
    body = (
      <>
        <div className="state">
          <Logo size={72} title={null} />
          <h1 className="t">{t.search.noResults(q)}</h1>
          <p className="d">
            {fix && (
              <>
                {t.search.didYouMean}{' '}
                <Link href={searchHref(fix)} className={s.fix}>
                  {fix}
                </Link>
                ?{' '}
              </>
            )}
            {t.search.noResultsBody}
          </p>
          <TryRow terms={examples} searchHref={searchHref} label={t.search.tryLabel} />
          <Link href={href('/')} className="btn primary" style={{ marginTop: 24 }}>
            {t.search.browse}
          </Link>
        </div>
        <h2 className={`h2 ${s.sect}`}>{t.search.atLevel}</h2>
        <div className={s.grid}>
          {recs.map((v) => (
            <VideoCard key={v.id} video={v} phone />
          ))}
        </div>
      </>
    );
  } else {
    const r = result;
    const wordLine = r.word && r.videos.find((h) => h.video.id === r.word!.videoId)?.line;
    const clipList = type === 'clips' ? r.clips : r.clips.slice(0, 4);
    const parts = [
      show('words') && r.word && wordLine && <WordResult key="word" hit={r.word} line={{ ...wordLine, videoId: r.word.videoId }} />,
      show('channels') && r.channels.map((c) => <ChannelResult key={c.id} channel={c} cefr={cefrOf(c)} />),
      show('videos') && r.videos.map((h) => <VideoResult key={h.video.id} hit={h} terms={r.terms} forms={index!.forms} topics={topicsOf(h.video.topicIds)} />),
      show('clips') && clipList.length > 0 && (
        <section key="clips" aria-label={t.search.clipsThatSay(q)}>
          <div className={s.sect}>
            <h2 className="h2 row grow" style={{ gap: 10 }}>
              <Icon name="clips" size={22} />
              {t.search.clipsThatSay(q)}
            </h2>
            {type === 'all' && r.clips.length > 4 && (
              <button type="button" className="btn tonal sm" onClick={() => setType('clips')}>
                {t.search.seeAll(r.clips.length)}
              </button>
            )}
          </div>
          <div className={s.grid}>
            {clipList.map((c: Clip) => (
              <ClipCard key={c.id} clip={c} video={byId.get(c.videoId)!} />
            ))}
          </div>
        </section>
      ),
    ]
      .flat()
      .filter(Boolean);
    body = (
      <>
        <h1 className="sr">{t.search.pageTitle(q)}</h1>
        {r.match === 'any' && <p className={`cap ${s.note}`}>{t.search.anyMatch}</p>}
        {parts.length > 0 ? (
          parts
        ) : (
          <div className={s.empty}>
            <p>{t.search.noneOfType}</p>
            <button type="button" className="btn tonal" style={{ marginTop: 12 }} onClick={clearFilters}>
              {t.search.clearFilters}
            </button>
          </div>
        )}
      </>
    );
  }

  return (
    <AppShell active="" channels={library.channels} query={q} searchPage>
      <div className={s.page}>
        {q && filters}
        {body}
      </div>
    </AppShell>
  );
}

function TryRow({ terms, searchHref, label }: { terms: readonly string[]; searchHref: (q: string) => string; label: string }) {
  if (terms.length === 0) return null;
  return (
    <div className={`row ${s.try}`}>
      <span className="cap" style={{ fontSize: 14 }}>
        {label}
      </span>
      {terms.map((x) => (
        <Link key={x} href={searchHref(x)} className="chip">
          <Icon name="search" size={15} />
          {x}
        </Link>
      ))}
    </div>
  );
}
