'use client';

import { Icon, Logo } from '@solotube/ui';
import Link from 'next/link';
import { useRouter } from 'next/navigation';
import { memo, useCallback, useEffect, useEffectEvent, useLayoutEffect, useMemo, useRef, useState, useSyncExternalStore, type RefObject } from 'react';
import { useHref, useLocale, useT } from '@/i18n';
import type { Cue, VideoDetail } from '@/lib/catalog/types';
import { formatDuration } from '@/lib/catalog/format';
import { TOPICS } from '@/lib/catalog/topics';
import type { Library } from '@/lib/data/library';
import { useMedia } from '@/lib/hooks/use-media';
import { fitOf } from '@/lib/level';
import { SPEEDS, stepSpeed } from '@/lib/player/rules';
import {
  addWatched,
  countLookup,
  FREE,
  isFinished,
  lookupsToday,
  saveProgress,
  setSettings,
  spendAiExplain,
  toggleIn,
  toggleWord,
  type LearnerState,
  type Settings,
} from '@/lib/store/learner';
import { learnerStore, useLearner } from '@/lib/store/store';
import { lookup, lemmaOf, toDict, type Dict } from '@/lib/words/dict';
import { normalizeWord, tokenize } from '@/lib/words/tokenize';
import { Avatar } from '@/components/cards/Avatar';
import { CompactItem } from '@/components/cards/Cards';
import { AppShell } from '@/components/shell/AppShell';
import { Dialog } from '@/components/ui/Dialog';
import { useToast } from '@/components/ui/Toast';
import { LearnControls } from './LearnControls';
import { fullscreenOk, Player, toggleFullscreen, type WordHit } from './Player';
import { ShortcutsDialog } from './ShortcutsDialog';
import { Transcript as TranscriptPanel } from './Transcript';
import { usePlayer } from './use-player';
import { alsoAt, keyAction, levelBars, newWordsFor, nextVideo, placeWordCard, shortGloss, upNext, type Placement, type UpNextFilter } from './watch-logic';
import { fetchJson } from '@/lib/data/client';
import { toExplains, type Explain } from '@/lib/words/explain';
import { WordCard, type WordCardProps } from './WordCard';
import w from './Watch.module.css';

const Transcript = memo(TranscriptPanel);

const selectSettings = (s: LearnerState) => s.settings;
const selectWords = (s: LearnerState) => s.words;
const selectFollows = (s: LearnerState) => s.follows;
const selectSavedVideos = (s: LearnerState) => s.savedVideos;

function subscribeOnline(cb: () => void) {
  window.addEventListener('online', cb);
  window.addEventListener('offline', cb);
  return () => {
    window.removeEventListener('online', cb);
    window.removeEventListener('offline', cb);
  };
}

const update = (fn: (s: LearnerState) => LearnerState) => learnerStore().update(fn);
const patchSettings = (patch: Partial<Settings>) => update((s) => setSettings(s, patch));

/** Resume point: where the learner left off, two seconds back; from the start if finished. */
/** Where playback starts: a `?t=` link (Search, shared lines), else where the learner left off. */
function resumeAt(id: string): number {
  const t = Number(new URLSearchParams(window.location.search).get('t'));
  if (t > 0) return t;
  const p = learnerStore().get().progress[id];
  if (!p || isFinished(p) || p.t < 5) return 0;
  return Math.max(0, p.t - 2);
}

/** AI explanations of the video's sentences, loaded the first time one is asked for. */
function useExplains(videoId: string) {
  const [explains, setExplains] = useState<Map<number, Explain> | null | 'loading'>(null);
  /** Spends one AI explain; false when none are left. */
  const onExplain = (): boolean => {
    const { state, ok } = spendAiExplain(learnerStore().get());
    if (!ok) return false;
    update(() => state);
    if (explains !== null) return true;
    setExplains('loading');
    fetchJson(`/data/explain/${videoId}.json`).then(
      (raw) => setExplains(toExplains(raw)),
      () => setExplains(new Map()),
    );
    return true;
  };
  return { explains, onExplain };
}

interface Lookup {
  hit: WordHit;
  word: string;
  lemma: string;
  limited: boolean;
}

function UpNextList({ library, video, filter, onFilter }: { library: Library; video: VideoDetail; filter: UpNextFilter; onFilter: (f: UpNextFilter) => void }) {
  const t = useT();
  const level = useLearner((s) => s.settings.level);
  const items = useMemo(() => upNext(library, video, level, filter), [library, video, level, filter]);
  const chips: [UpNextFilter, string][] = [
    ['all', t.watch.chipsAll],
    ['level', t.watch.chipsLevel],
    ['channel', t.watch.chipsFrom(video.channel.title)],
    ['clips', t.watch.chipsClips],
  ];
  return (
    <>
      <div className={w.chips}>
        {chips.map(([k, label]) => (
          <button key={k} type="button" className="chip" aria-pressed={filter === k} onClick={() => onFilter(k)}>
            {label}
          </button>
        ))}
      </div>
      <div className={w.list}>
        {items.length === 0 && <div className={w.empty}>{t.watch.noUpNext}</div>}
        {items.map((x) =>
          x.kind === 'clip' ? (
            <CompactItem key={`c-${x.clip.id}`} video={x.video} clip={x.clip} note={x.clip.videoId === video.id ? t.watch.fromThisVideo : undefined} />
          ) : (
            <CompactItem key={x.video.id} video={x.video} />
          ),
        )}
      </div>
    </>
  );
}

function VocabList({
  dict,
  video,
  cues,
  level,
  saved,
  onSave,
}: {
  dict: Dict | null;
  video: VideoDetail;
  cues: readonly Cue[];
  level: Settings['level'];
  saved: ReadonlySet<string>;
  onSave: (lemma: string) => void;
}) {
  const t = useT();
  if (!dict) return <div className="sk" style={{ height: 200, marginTop: 12 }} />;
  const words = newWordsFor(dict.vocab, level, new Set(), 30);
  if (words.length === 0) return <div className={w.empty}>{t.watch.noVocab}</div>;
  return (
    <div className={w.wordsList}>
      {words.map((v) => {
        const e = dict.entries[v.lemma]!;
        const on = saved.has(v.lemma);
        const first = cues.findIndex((c) => tokenize(c.en).some((tk) => tk.word && lemmaOf(dict, tk.word) === v.lemma));
        return (
          <div key={v.lemma} className={w.wordsRow} data-video={video.id} data-cue={first}>
            <div className="grow">
              <div style={{ fontWeight: 700 }} lang="en">
                {v.lemma} <span className="cap">{e.ipaUs}</span>
              </div>
              <div style={{ color: 'var(--gold)', fontSize: 14 }} lang="vi">
                {e.meaning}
              </div>
            </div>
            <button
              type="button"
              className="ibtn"
              aria-pressed={on}
              aria-label={`${on ? t.word.remove : t.word.save}: ${v.lemma}`}
              title={on ? t.word.remove : t.word.save}
              onClick={() => onSave(v.lemma)}
              style={{ color: on ? 'var(--gt)' : 'var(--t2)' }}
            >
              <Icon name={on ? 'bookmarkFill' : 'bookmark'} size={20} />
            </button>
          </div>
        );
      })}
    </div>
  );
}

/** The Watch page (client): player, learning controls, word card, details, Up next and Transcript. */
export function WatchView({ video, cues, library }: { video: VideoDetail; cues: Cue[]; library: Library }) {
  const t = useT();
  const locale = useLocale();
  const href = useHref();
  const router = useRouter();
  const toast = useToast();
  const settings = useLearner(selectSettings);
  const words = useLearner(selectWords);
  const follows = useLearner(selectFollows);
  const savedVideos = useLearner(selectSavedVideos);
  const phone = useMedia('(max-width: 699px)');
  const touch = useMedia('(hover: none), (pointer: coarse)');
  const noSubs = cues.length === 0;

  const savedSet = useMemo(() => new Set(words.map((x) => x.lemma)), [words]);
  const [dict, setDict] = useState<Dict | null>(null);
  const { explains, onExplain } = useExplains(video.id);
  const [look, setLook] = useState<Lookup | null>(null);
  const [place, setPlace] = useState<Placement | null>(null);
  const [sheetTop, setSheetTop] = useState(0);
  const [tab, setTab] = useState<'next' | 'tr' | 'words' | 'about'>('next');
  const [filter, setFilter] = useState<UpNextFilter>('all');
  const [theater, setTheater] = useState(false);
  const [help, setHelp] = useState(false);
  const [vocabOpen, setVocabOpen] = useState(false);
  const [descOpen, setDescOpen] = useState(false);
  const box = useRef<HTMLDivElement>(null);
  const card = useRef<HTMLDivElement>(null);
  const lookEl = useRef<HTMLElement | null>(null);
  const lookOpen = useRef(false);

  const next = useMemo(() => nextVideo(library, video, settings.level), [library, video, settings.level]);
  // The end card only offers a next video when there is one.
  const onNext = useCallback(() => router.push(href(`/watch/${next!.id}`)), [next, router, href]);

  const player = usePlayer({
    videoId: video.id,
    cues,
    duration: video.durationSec,
    startAt: typeof window === 'undefined' ? 0 : resumeAt(video.id),
    rate: settings.rate,
    autoPause: settings.autoPause,
    hooks: {
      onProgress: (pos, d) => update((s) => saveProgress(s, video.id, pos, d, Date.now())),
      onWatched: (sec) => update((s) => addWatched(s, sec, Date.now())),
    },
  });
  const { session, snap } = player;

  // Dictionary slice for this video (word lookups, "New words for you").
  useEffect(() => {
    let live = true;
    fetchJson(`/data/dict/${video.id}.json`).then(
      (raw) => live && setDict(toDict(raw)),
      () => live && setDict(toDict({})),
    );
    return () => {
      live = false;
    };
  }, [video.id]);

  // Settings follow the learner across videos.
  useEffect(() => {
    if (session && session.get().rate !== settings.rate) session.setRate(settings.rate);
  }, [session, settings.rate]);
  useEffect(() => {
    session?.setAutoPause(settings.autoPause);
  }, [session, settings.autoPause]);

  const online = useSyncExternalStore(
    subscribeOnline,
    () => navigator.onLine,
    () => true,
  );
  const [retried, setRetried] = useState(false);
  const offline = !online && !retried;

  // ---------- words ----------

  const closeLookup = useCallback(() => {
    if (!lookOpen.current) return;
    lookOpen.current = false;
    session?.endLookup();
    lookEl.current?.focus?.({ preventScroll: true });
    setLook(null);
    setPlace(null);
  }, [session]);

  const onWord = useCallback(
    (hit: WordHit, el: HTMLElement) => {
      const cue = cues[hit.cue]!;
      const word = tokenize(cue.en)[hit.token]!.word;
      const lemma = (dict && lemmaOf(dict, word)) ?? normalizeWord(word);
      const { state, result } = countLookup(learnerStore().get(), lemma, Date.now());
      update(() => state);
      lookEl.current = el;
      if (!lookOpen.current) {
        lookOpen.current = true;
        session?.beginLookup();
      }
      setLook({ hit, word, lemma, limited: result === 'limit' });
    },
    [cues, dict, session],
  );

  // Only called while a card is open.
  const saveLooked = useCallback(() => {
    const l = look!;
    const cue = cues[l.hit.cue]!;
    const { state, result } = toggleWord(
      learnerStore().get(),
      {
        lemma: l.lemma,
        word: l.word,
        videoId: video.id,
        t: cue.s,
        en: cue.en,
        vi: cue.vi,
      },
      Date.now(),
    );
    update(() => state);
    if (result === 'saved') toast({ text: t.word.savedToast(l.lemma), icon: 'bookmarkFill' });
    if (result === 'removed') toast({ text: t.word.removedToast(l.lemma), icon: 'bookmark' });
  }, [look, cues, video.id, toast, t]);

  const saveVocab = useCallback(
    (lemma: string) => {
      // The vocabulary list only shows once the dictionary is in.
      const i = cues.findIndex((c) => tokenize(c.en).some((tk) => tk.word && lemmaOf(dict!, tk.word) === lemma));
      const cue = cues[i];
      const { state, result } = toggleWord(
        learnerStore().get(),
        {
          lemma,
          word: lemma,
          videoId: video.id,
          t: cue?.s ?? 0,
          en: cue?.en ?? '',
          vi: cue?.vi ?? '',
        },
        Date.now(),
      );
      update(() => state);
      if (result === 'full') toast({ text: t.word.fullTitle, icon: 'bookmark' });
      else
        toast({
          text: result === 'saved' ? t.word.savedToast(lemma) : t.word.removedToast(lemma),
          icon: result === 'saved' ? 'bookmarkFill' : 'bookmark',
        });
    },
    [dict, cues, video.id, toast, t],
  );

  // Card placement (desktop and tablet); phones use a bottom sheet.
  useLayoutEffect(() => {
    if (!look) return;
    const measure = () => {
      if (phone) return setSheetTop(Math.max(0, box.current!.getBoundingClientRect().bottom));
      const pl = box.current!.getBoundingClientRect();
      const el = lookEl.current;
      const anchor = el?.isConnected ? el : (box.current!.querySelector<HTMLElement>('.w-on') ?? box.current!);
      const a = anchor.getBoundingClientRect();
      const caps = box.current!.querySelector(`.${w.caps}`)?.getBoundingClientRect();
      const c = card.current!;
      setPlace(
        placeWordCard({
          player: {
            left: pl.left,
            top: pl.top,
            width: pl.width,
            height: pl.height,
          },
          word: { left: a.left, top: a.top, width: a.width, height: a.height },
          captionsTop: caps ? caps.top : pl.bottom - 76,
          viewport: document.documentElement.clientWidth,
          card: { width: c.offsetWidth, height: c.offsetHeight },
        }),
      );
    };
    measure();
    // The captions slide up when the paused controls appear (0.2 s): measure again after.
    const again = setTimeout(measure, 260);
    window.addEventListener('resize', measure);
    window.addEventListener('scroll', measure, true);
    return () => {
      clearTimeout(again);
      window.removeEventListener('resize', measure);
      window.removeEventListener('scroll', measure, true);
    };
  }, [look, phone, explains]);

  // Focus moves into the card when it opens (keyboard users), back to the word on close.
  useEffect(() => {
    if (look) card.current?.focus({ preventScroll: true });
  }, [look?.hit.cue, look?.hit.token]); // eslint-disable-line react-hooks/exhaustive-deps

  // Click outside the card closes it.
  useEffect(() => {
    if (!look) return;
    const onDown = (e: PointerEvent) => {
      const el = e.target as Element;
      if (card.current?.contains(el) || el.closest?.('.w')) return;
      closeLookup();
    };
    document.addEventListener('pointerdown', onDown, true);
    return () => document.removeEventListener('pointerdown', onDown, true);
  }, [look, closeLookup]);

  // ---------- controls ----------

  const setRate = (r: number) => patchSettings({ rate: r });
  const toggleEn = useCallback(() => patchSettings({ showEn: !learnerStore().get().settings.showEn }), []);
  const toggleVi = useCallback(() => patchSettings({ showVi: !learnerStore().get().settings.showVi }), []);
  const toggleLoop = useCallback(() => session?.setLoop(!session.get().loop), [session]);
  const toggleFollow = useCallback(
    () =>
      patchSettings({
        followAlong: !learnerStore().get().settings.followAlong,
      }),
    [],
  );
  const onLine = useCallback((i: number) => session?.playSentence(i), [session]);
  const captions = () => {
    const on = settings.showEn || settings.showVi;
    patchSettings({ showEn: !on, showVi: !on });
  };
  const cycleSpeed = () => {
    const i = SPEEDS.findIndex((s) => s === settings.rate);
    setRate(SPEEDS[(i + 1) % SPEEDS.length]!);
  };

  // Keyboard shortcuts.
  const onKey = useEffectEvent((e: KeyboardEvent) => {
    const a = keyAction(e, e.target);
    if (!a || !session) return;
    const fn: Record<typeof a, () => void> = {
      play: () => session.togglePlay(),
      prev: () => session.prev(),
      next: () => session.next(),
      loop: () => !noSubs && toggleLoop(),
      autoPause: () => !noSubs && patchSettings({ autoPause: !settings.autoPause }),
      slower: () => setRate(stepSpeed(settings.rate, -1)),
      faster: () => setRate(stepSpeed(settings.rate, 1)),
      en: () => !noSubs && toggleEn(),
      vi: () => !noSubs && toggleVi(),
      save: () => look && !look.limited && saveLooked(),
      close: closeLookup,
      full: () => fullscreenOk() && toggleFullscreen(box.current!),
      theater: () => setTheater((x) => !x),
      mute: () => session.toggleMute(),
      captions: () => !noSubs && captions(),
      help: () => setHelp(true),
    };
    e.preventDefault();
    fn[a]();
  });
  useEffect(() => {
    const on = (e: KeyboardEvent) => onKey(e);
    window.addEventListener('keydown', on);
    return () => window.removeEventListener('keydown', on);
  }, []);

  // ---------- render ----------

  const lookCue = look ? cues[look.hit.cue]! : null;
  const entry = look && dict ? lookup(dict, look.word) : null;
  const also = look && dict && entry ? alsoAt(cues, dict, look.lemma, look.hit.cue) : null;
  const explain: Explain | 'loading' | null = explains === 'loading' ? 'loading' : look && explains ? (explains.get(cues[look.hit.cue]!.i) ?? null) : null;
  const usedToday = useLearner((s) => lookupsToday(s, Date.now()));
  const aiUsed = useLearner((s) => s.aiUsed);
  const following = follows.includes(video.channel.id);
  const videoSaved = savedVideos.includes(video.id);
  const fit = fitOf(video.cefr, settings.level);
  const newWords = dict ? newWordsFor(dict.vocab, settings.level, savedSet) : [];
  const channel = library.channels.find((c) => c.id === video.channel.id);
  const date = new Intl.DateTimeFormat(locale === 'vi' ? 'vi-VN' : 'en-US', {
    year: 'numeric',
    month: 'short',
    day: 'numeric',
    timeZone: 'UTC',
  }).format(new Date(video.publishedAt));
  const topics = video.topicIds.map((id) => TOPICS.find((x) => x.id === id)?.slug).filter((x): x is string => !!x);
  const off = snap.unavailable || player.failed;

  const share = async () => {
    const url = `${window.location.origin}${href(`/watch/${video.id}`)}`;
    const nav = navigator as Navigator & {
      share?: (d: ShareData) => Promise<void>;
    };
    if (nav.share && touch) {
      await nav
        .share({
          title: video.title,
          text: t.watch.shareText(video.title),
          url,
        })
        .catch(() => {});
      return;
    }
    await navigator.clipboard?.writeText(url).catch(() => {});
    toast({ text: t.common.copied, icon: 'link' });
  };

  const cardProps: Omit<WordCardProps, 'variant'> | null =
    look && lookCue
      ? {
          word: look.word,
          entry,
          cue: lookCue,
          saved: savedSet.has(look.lemma),
          lookupsUsed: usedToday,
          limited: look.limited,
          full: words.length >= FREE.savedWords,
          also: also === null ? null : { index: also, at: cues[also]!.s },
          explain,
          aiLeft: Math.max(0, FREE.aiExplains - aiUsed),
          onClose: closeLookup,
          onSave: saveLooked,
          onAlso: (i: number) => {
            closeLookup();
            session?.playSentence(i);
          },
          onExplain,
        }
      : null;

  const learn = (
    <LearnControls
      s={{
        rate: settings.rate,
        en: settings.showEn,
        vi: settings.showVi,
        loop: snap.loop,
        autoPause: settings.autoPause,
        index: snap.index,
        total: cues.length,
        noSubs,
        off,
      }}
      on={{
        prev: () => session?.prev(),
        next: () => session?.next(),
        speed: cycleSpeed,
        en: toggleEn,
        vi: toggleVi,
        loop: toggleLoop,
        autoPause: () => patchSettings({ autoPause: !settings.autoPause }),
        shortcuts: () => setHelp(true),
      }}
    />
  );

  const transcript = (
    <Transcript
      cues={cues}
      index={snap.index}
      showEn={settings.showEn}
      showVi={settings.showVi}
      onEn={toggleEn}
      onVi={toggleVi}
      followAlong={settings.followAlong}
      onFollow={toggleFollow}
      dict={dict}
      saved={savedSet}
      active={look?.hit ?? null}
      onWord={onWord}
      onLine={onLine}
      loop={snap.loop}
      onLoop={toggleLoop}
      touch={touch}
      phone={phone}
    />
  );

  const followBtn = (
    <button
      type="button"
      className={`btn ${following ? 'tonal' : 'primary'} ${phone ? 'sm' : ''}`}
      aria-pressed={following}
      onClick={() => {
        update((s) => toggleIn(s, 'follows', video.channel.id));
        toast({
          text: following ? t.watch.unfollowed(video.channel.title) : t.watch.followed(video.channel.title),
          icon: 'users',
        });
      }}
    >
      {following ? t.common.following : t.common.follow}
    </button>
  );

  const channelRow = (
    <div className={w.chrow} style={phone ? { padding: '12px 16px', marginTop: 0 } : undefined}>
      <Link href={href(`/channel/${video.channel.id}`)} aria-label={video.channel.title}>
        <Avatar name={video.channel.title} src={video.channel.thumbnailUrl} size={phone ? 36 : 40} />
      </Link>
      <div style={{ minWidth: 0 }} className={phone ? 'grow' : ''}>
        <Link href={href(`/channel/${video.channel.id}`)} className={`${w.chName} clamp1`} style={{ display: 'block' }}>
          {video.channel.title}
        </Link>
        <div className="cap">{t.watch.channelStats(channel?.videoIds.length ?? 1, channel?.clipCount ?? 0)}</div>
      </div>
      {followBtn}
      {!phone && (
        <div className={w.actions}>
          {!noSubs && (
            <button type="button" className="btn tonal" aria-label={t.watch.wordsInVideo} onClick={() => setVocabOpen(true)}>
              <Icon name="words" size={17} />
              <span className={w.actLbl}>{t.watch.wordsInVideo}</span>
              {dict && <span className="lvl">{newWordsFor(dict.vocab, settings.level, new Set(), 30).length}</span>}
            </button>
          )}
          <button
            type="button"
            className="btn tonal"
            aria-pressed={videoSaved}
            aria-label={videoSaved ? t.watch.savedVideo : t.watch.saveVideo}
            onClick={() => {
              update((s) => toggleIn(s, 'savedVideos', video.id));
              toast({
                text: videoSaved ? t.watch.videoRemoved : t.watch.videoSaved,
                icon: 'bookmark',
              });
            }}
          >
            <Icon name={videoSaved ? 'bookmarkFill' : 'bookmark'} size={17} />
            <span className={w.actLbl}>{videoSaved ? t.watch.savedVideo : t.watch.saveVideo}</span>
          </button>
          <button type="button" className="btn tonal" aria-label={t.common.share} onClick={share}>
            <Icon name="share" size={17} />
            <span className={w.actLbl}>{t.common.share}</span>
          </button>
        </div>
      )}
    </div>
  );

  const levelPanel = (
    <div className={`${w.panel} ${w.levelPanel}`}>
      <div style={{ width: 240, flex: 'none' }}>
        <div className="row" style={{ gap: 8 }}>
          <span className="lvl">{video.cefr}</span>
          <span style={{ fontWeight: 700 }}>{t.common.fit[fit]}</span>
        </div>
        <div className={w.meter} aria-hidden="true">
          {Array.from({ length: 10 }, (_, i) => (
            <i key={i} className={i < levelBars(video.level) ? w.f : ''} />
          ))}
        </div>
        <div className="cap" style={{ marginTop: 8 }}>
          {t.watch.levelNote}
        </div>
      </div>
      {newWords.length > 0 && (
        <>
          <div className={w.vsep} />
          <div className="grow" style={{ minWidth: 240 }}>
            <div className="over" style={{ marginBottom: 8 }}>
              {t.watch.newWords}
            </div>
            <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
              {newWords.map((v) => (
                <button key={v.lemma} type="button" className={w.wchip} onClick={() => saveVocab(v.lemma)} aria-label={`${t.word.save}: ${v.lemma}`}>
                  <span lang="en">{v.lemma}</span>
                  <span className={w.gloss} lang="vi">
                    {shortGloss(dict!.entries[v.lemma]!.meaning)}
                  </span>
                </button>
              ))}
            </div>
          </div>
        </>
      )}
    </div>
  );

  const about = (
    <div className={w.panel} style={phone ? { margin: 16 } : undefined}>
      <div style={{ fontWeight: 600 }}>
        {date} · {formatDuration(video.durationSec)}
        {topics.map((slug) => ` · ${t.home.topicNames[slug]}`).join('')}
      </div>
      {video.description && (
        <>
          <div className={`${w.desc} ${descOpen ? '' : w.descClamp}`}>{video.description}</div>
          <button type="button" style={{ marginTop: 4, fontWeight: 600, height: 40 }} onClick={() => setDescOpen((x) => !x)} aria-expanded={descOpen}>
            {descOpen ? t.watch.showLess : t.watch.showMore}
          </button>
        </>
      )}
      <div className={w.meta}>
        <span>
          <Icon name="cc" size={15} />
          {t.watch.languages} · <span lang="vi">Tiếng Việt</span>
        </span>
        <span>
          <Icon name="info" size={15} />
          {t.watch.sourceNote}
        </span>
      </div>
    </div>
  );

  const noSubsBanner = noSubs && (
    <div
      className={w.panel}
      style={{
        display: 'flex',
        gap: 16,
        alignItems: 'center',
        flexWrap: 'wrap',
        margin: phone ? 16 : undefined,
      }}
    >
      <Logo size={44} />
      <div className="grow" style={{ minWidth: 200 }}>
        <div style={{ fontWeight: 700 }}>{t.watch.noSubsTitle}</div>
        <div className="cap" style={{ fontSize: 13, marginTop: 2, lineHeight: '18px' }}>
          {t.watch.noSubsBody}
        </div>
      </div>
      <Link href={href('/')} className="btn primary">
        {t.watch.withSubs}
      </Link>
    </div>
  );

  const cardEl = <CardHost phone={phone} place={place} sheetTop={sheetTop} cardRef={card} label={look ? t.word.card(look.word) : ''} props={cardProps} />;

  const playerEl = (
    <Player
      video={video}
      cues={cues}
      host={player.host}
      box={box}
      session={session}
      snap={snap}
      failed={player.failed}
      retry={player.retry}
      showEn={settings.showEn}
      showVi={settings.showVi}
      onCaptions={captions}
      dict={dict}
      saved={savedSet}
      active={look?.hit ?? null}
      onWord={onWord}
      lookupOpen={!!look}
      theater={theater}
      onTheater={() => setTheater((x) => !x)}
      next={next}
      autoplay={settings.autoplay}
      onNext={onNext}
    />
  );

  const sideTabs = (
    <div className={w.tabs} role="tablist">
      <button type="button" role="tab" className={w.tab} aria-selected={tab !== 'tr'} onClick={() => setTab('next')}>
        {t.watch.upNext}
      </button>
      <button type="button" role="tab" className={w.tab} aria-selected={tab === 'tr'} onClick={() => setTab('tr')} disabled={noSubs}>
        <Icon name="list" size={16} />
        {t.watch.transcript}
        <span className={w.tabN}>{noSubs ? '–' : cues.length}</span>
      </button>
    </div>
  );

  return (
    <AppShell active="" channels={library.channels} mode="watch">
      {phone ? (
        <div className={w.watch}>
          {playerEl}
          {learn}
          {tab !== 'tr' && (
            <>
              <div className={w.mHead}>
                <h1 className={w.mTitle}>{video.title}</h1>
                <div className="row" style={{ gap: 8, marginTop: 6 }}>
                  <span className="lvl">{video.cefr}</span>
                  <span className="cap" style={{ fontSize: 13 }}>
                    {t.common.fit[fit]} · {formatDuration(video.durationSec)} · {video.publishedAt.slice(0, 4)}
                  </span>
                </div>
              </div>
              {channelRow}
            </>
          )}
          {noSubsBanner}
          <div className={w.mtabs} role="tablist">
            {(
              [
                ['next', t.watch.upNext],
                ['tr', t.watch.transcript],
                ['words', t.watch.wordsTab],
                ['about', t.watch.about],
              ] as const
            ).map(([k, label]) => (
              <button
                key={k}
                type="button"
                role="tab"
                className={w.tab}
                aria-selected={tab === k}
                onClick={() => setTab(k)}
                disabled={noSubs && (k === 'tr' || k === 'words')}
              >
                {label}
              </button>
            ))}
          </div>
          {tab === 'next' && <UpNextList library={library} video={video} filter={filter} onFilter={setFilter} />}
          {tab === 'tr' && transcript}
          {tab === 'words' && (
            <div style={{ padding: '0 16px' }}>
              <VocabList dict={dict} video={video} cues={cues} level={settings.level} saved={savedSet} onSave={saveVocab} />
            </div>
          )}
          {tab === 'about' && (
            <>
              <div style={{ margin: '0 16px' }}>{levelPanel}</div>
              {about}
            </>
          )}
        </div>
      ) : (
        <div className={`${w.watch} ${theater ? w.theater : ''}`}>
          <div className={w.wl}>
            {playerEl}
            {learn}
            {noSubsBanner}
            <h1 className={w.vtitle}>{video.title}</h1>
            {channelRow}
            {levelPanel}
            {about}
          </div>
          <div className={w.wr}>
            {sideTabs}
            {tab === 'tr' && !noSubs ? (
              <>
                {transcript}
                <div className={w.sect}>
                  <div className={w.sectT}>{t.watch.upNext}</div>
                  <AutoplaySwitch on={settings.autoplay} />
                </div>
                <UpNextList library={library} video={video} filter={filter} onFilter={setFilter} />
              </>
            ) : (
              <>
                <div className={w.sect} style={{ marginBottom: 0 }}>
                  <span className="grow" />
                  <AutoplaySwitch on={settings.autoplay} />
                </div>
                <UpNextList library={library} video={video} filter={filter} onFilter={setFilter} />
              </>
            )}
          </div>
        </div>
      )}
      {cardEl}
      {help && <ShortcutsDialog onClose={() => setHelp(false)} />}
      {vocabOpen && (
        <Dialog label={t.watch.wordsInVideo} onClose={() => setVocabOpen(false)} sheetOnPhone>
          <div className="row">
            <h2 className="grow" style={{ fontSize: 20, fontWeight: 700 }}>
              {t.watch.wordsInVideo}
            </h2>
            <button
              type="button"
              className="ibtn"
              aria-label={t.common.closeEsc}
              onClick={() => setVocabOpen(false)}
              style={{ marginRight: -8, color: 'var(--t2)' }}
            >
              <Icon name="x" size={20} />
            </button>
          </div>
          <VocabList dict={dict} video={video} cues={cues} level={settings.level} saved={savedSet} onSave={saveVocab} />
        </Dialog>
      )}
      {offline && (
        <div className="toast" role="status" style={{ zIndex: 90 }}>
          <Icon name="wifiOff" size={22} />
          <div className="grow">
            <div style={{ fontWeight: 700, fontSize: 14 }}>{t.watch.offlineTitle}</div>
            <div style={{ fontSize: 13, color: '#B0B0B0', marginTop: 2 }}>{t.watch.offlineBody}</div>
          </div>
          <button type="button" className={`btn sm ${w.light}`} onClick={() => navigator.onLine && (setRetried(true), player.retry())}>
            <Icon name="refresh" size={15} />
            {t.common.retry}
          </button>
        </div>
      )}
    </AppShell>
  );
}

/** The word card's frame: a bottom sheet on phones, a positioned popover elsewhere. */
function CardHost({
  phone,
  place,
  sheetTop,
  cardRef,
  label,
  props,
}: {
  phone: boolean;
  place: Placement | null;
  sheetTop: number;
  cardRef: RefObject<HTMLDivElement | null>;
  label: string;
  props: Omit<WordCardProps, 'variant'> | null;
}) {
  if (!props) return null;
  if (phone) {
    return (
      <>
        <div className={w.sheetScrim} style={{ top: sheetTop }} />
        <div ref={cardRef} className={w.wsheet} role="dialog" aria-label={label} tabIndex={-1}>
          <div className="grab" aria-hidden="true" />
          <WordCard variant="sheet" {...props} />
        </div>
      </>
    );
  }
  return (
    <div
      ref={cardRef}
      className={`${w.pop} ${place?.arrow === 'down' ? w.arrowDown : place?.arrow === 'up' ? w.arrowUp : ''}`}
      role="dialog"
      aria-label={label}
      tabIndex={-1}
      style={{
        left: place?.left ?? -9999,
        top: place?.top ?? 0,
        ['--ax' as string]: `${place?.arrowX ?? 0}px`,
      }}
    >
      <WordCard variant="pop" {...props} />
    </div>
  );
}

function AutoplaySwitch({ on }: { on: boolean }) {
  const t = useT();
  return (
    <button type="button" role="switch" aria-checked={on} className={w.switchRow} onClick={() => patchSettings({ autoplay: !on })}>
      {t.watch.autoplay}
      <i className={w.toggle} />
    </button>
  );
}
