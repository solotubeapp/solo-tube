'use client';

import { Icon } from '@solotube/ui';
import Link from 'next/link';
import { useCallback, useEffect, useEffectEvent, useMemo, useRef, useState, useSyncExternalStore } from 'react';
import { useHref, useT } from '@/i18n';
import type { Clip } from '@/lib/catalog/clips';
import type { Cue, VideoCard } from '@/lib/catalog/types';
import { loadCues, loadDict } from '@/lib/data/client';
import type { Library } from '@/lib/data/library';
import { TOUCH, useMedia } from '@/lib/hooks/use-media';
import { fitOf } from '@/lib/level';
import { clock, SPEEDS, stepSpeed } from '@/lib/player/rules';
import { addWatched, setSettings, toggleIn, toggleWord, type LearnerState, type Settings } from '@/lib/store/learner';
import { learnerStore, noSubscribe, useLearner } from '@/lib/store/store';
import type { Dict } from '@/lib/words/dict';
import { Avatar } from '@/components/cards/Avatar';
import { CompactItem } from '@/components/cards/Cards';
import { AppShell } from '@/components/shell/AppShell';
import { Dialog } from '@/components/ui/Dialog';
import { useToast } from '@/components/ui/Toast';
import { LearnControls } from '@/components/watch/LearnControls';
import { fullscreenOk, Player, toggleFullscreen, Words } from '@/components/watch/Player';
import { ShortcutsDialog } from '@/components/watch/ShortcutsDialog';
import { usePlayer } from '@/components/watch/use-player';
import { SHEET_MEDIA, useWordLookup } from '@/components/watch/use-word-lookup';
import { keyAction, shortGloss } from '@/components/watch/watch-logic';
import w from '@/components/watch/Watch.module.css';
import { chipFrom, clipChipKey, clipChips, clipCues, clipKey, clipQueue, clipWords, cueWith, neighbours, videoOf, type ClipChip } from './clips-logic';
import k from './Clips.module.css';

const update = (fn: (s: LearnerState) => LearnerState) => learnerStore().update(fn);
const patchSettings = (patch: Partial<Settings>) => update((s) => setSettings(s, patch));
const search = () => window.location.search;

/** Saves (or removes) a word of the clip with the first line that says it. */
function saveWord(state: LearnerState, dict: Dict, cues: readonly Cue[], videoId: string, lemma: string) {
  const cue = cueWith(dict, cues, lemma)!;
  return toggleWord(state, { lemma, word: lemma, videoId, t: cue.s, en: cue.en, vi: cue.vi }, Date.now());
}

/** A video's subtitles: the server's for the first clip, fetched for the rest. */
function useCues(videoId: string, initial: { videoId: string; cues: Cue[] } | null) {
  const [loaded, setLoaded] = useState<{ videoId: string; cues: Cue[] | 'failed' } | null>(null);
  const [attempt, setAttempt] = useState(0);
  const own = initial?.videoId === videoId ? initial.cues : null;
  useEffect(() => {
    if (own) return;
    let live = true;
    loadCues(videoId).then(
      (cues) => live && setLoaded({ videoId, cues }),
      () => live && setLoaded({ videoId, cues: 'failed' }),
    );
    return () => {
      live = false;
    };
  }, [videoId, own, attempt]);
  const cues = own ?? (loaded?.videoId === videoId ? loaded.cues : null);
  return { cues, retry: () => (setLoaded(null), setAttempt((n) => n + 1)) };
}

/**
 * Clips: short lessons cut from the catalog's videos, one after another like a feed.
 * The queue comes from the chips (For you, At your level, Following, a channel, topics);
 * ↑ / ↓ and the Next clips list move through it, and the address follows the clip.
 */
export function ClipsView({ library, initial }: { library: Library; initial: { clip: Clip; cues: Cue[] } | null }) {
  const t = useT();
  const href = useHref();
  const phone = useMedia('(max-width: 699px)');
  const level = useLearner((s) => s.settings.level);
  const follows = useLearner((s) => s.follows);
  const query = useSyncExternalStore(noSubscribe, search, () => '');
  const params = useMemo(() => new URLSearchParams(query), [query]);
  const channelParam = params.get('channel');
  const chips = useMemo(() => clipChips(library, channelParam), [library, channelParam]);
  const [picked, setPicked] = useState<ClipChip | null>(null);
  const chip = picked ?? chipFrom(chips, params.get('chip'), channelParam);
  const queue = useMemo(() => clipQueue(library, chip, { level, follows }), [library, chip, level, follows]);
  const [currentId, setCurrentId] = useState<string | null>(initial?.clip.id ?? null);
  const clip = library.clips.find((c) => c.id === currentId) ?? queue[0] ?? null;
  const { prev, next } = clip ? neighbours(queue, clip.id) : { prev: null, next: null };
  const { cues, retry } = useCues(clip?.videoId ?? '', initial && { videoId: initial.clip.videoId, cues: initial.cues });

  const go = useCallback(
    (c: Clip | null, keepChip?: ClipChip) => {
      if (!c) return;
      setCurrentId(c.id);
      const q = new URLSearchParams();
      const ch = keepChip ?? chip;
      if (ch.kind === 'channel') q.set('channel', ch.id);
      else if (ch.kind !== 'forYou') q.set('chip', clipChipKey(ch));
      const qs = q.toString();
      // A new history entry per clip, so Back returns to the clip before.
      window.history.pushState(window.history.state, '', `${href(`/clips/${c.id}`)}${qs ? `?${qs}` : ''}`);
    },
    [chip, href],
  );
  useEffect(() => {
    const onPop = () => setCurrentId(/\/clips\/([^/?#]+)/.exec(window.location.pathname)?.[1] ?? null);
    window.addEventListener('popstate', onPop);
    return () => window.removeEventListener('popstate', onPop);
  }, []);
  const pickChip = (c: ClipChip) => {
    setPicked(c);
    const first = clipQueue(library, c, { level, follows })[0];
    if (first) go(first, c);
    else setCurrentId(null);
  };

  const chipLabel = (c: ClipChip) =>
    c.kind === 'topic' ? t.home.topicNames[c.slug] : c.kind === 'channel' ? library.channels.find((x) => x.id === c.id)!.title : t.clips.chips[c.kind];

  const chipRow = (
    <div className={w.chips} role="group" aria-label={t.clips.chipsLabel}>
      {chips.map((c) => (
        <button key={clipChipKey(c)} type="button" className="chip" aria-pressed={clipChipKey(c) === clipChipKey(chip)} onClick={() => pickChip(c)}>
          {chipLabel(c)}
        </button>
      ))}
    </div>
  );

  const empty = (
    <div className={`state ${k.empty}`}>
      <Icon name="clips" size={48} />
      <div className="t">{t.clips.emptyTitle}</div>
      <div className="d">{chip.kind === 'following' ? t.clips.emptyFollowing : t.clips.emptyBody}</div>
      <button type="button" className="btn primary" onClick={() => pickChip({ kind: 'forYou' })}>
        {t.clips.seeAll}
      </button>
    </div>
  );

  const queueList = (
    <div className={k.queue}>
      <div className={k.queueHead}>
        <h2 className="grow">{t.clips.nextClips}</h2>
        <span className="cap">
          {chipLabel(chip)} · {level}
        </span>
      </div>
      <div className={w.list}>
        {queue
          .filter((c) => c.id !== clip?.id)
          .map((c) => (
            <CompactItem
              key={c.id}
              video={videoOf(library, c)}
              clip={c}
              note={c.id === next?.id ? t.clips.next : undefined}
              className={c.id === next?.id ? k.qNext : ''}
              onSelect={() => go(c)}
            />
          ))}
      </div>
    </div>
  );

  return (
    <AppShell active="clips" channels={library.channels}>
      <div className={k.page}>
        {chipRow}
        {!clip ? (
          empty
        ) : (
          <div className={k.layout}>
            <ClipPane
              key={clip.id}
              clip={clip}
              video={videoOf(library, clip)}
              cues={cues}
              retry={retry}
              library={library}
              next={next}
              prev={prev}
              go={go}
              phone={phone}
            />
            {!phone && (
              <div className={k.arrows}>
                <button
                  type="button"
                  className="ibtn tonal"
                  aria-label={`${t.clips.prevClip} (↑)`}
                  title={t.clips.prevClip}
                  disabled={!prev}
                  onClick={() => go(prev)}
                >
                  <Icon name="arrowUp" size={22} />
                </button>
                <button
                  type="button"
                  className={`ibtn ${k.down}`}
                  aria-label={`${t.clips.nextClip} (↓)`}
                  title={t.clips.nextClip}
                  disabled={!next}
                  onClick={() => go(next)}
                >
                  <Icon name="arrowDown" size={22} />
                </button>
                <span className="cap pt-mouse">↑ ↓</span>
              </div>
            )}
            {!phone && queueList}
          </div>
        )}
      </div>
    </AppShell>
  );
}

function ClipPane({
  clip,
  video,
  cues: allCues,
  retry,
  library,
  next,
  prev,
  go,
  phone,
}: {
  clip: Clip;
  video: VideoCard;
  cues: Cue[] | 'failed' | null;
  retry: () => void;
  library: Library;
  next: Clip | null;
  prev: Clip | null;
  go: (c: Clip | null) => void;
  phone: boolean;
}) {
  const t = useT();
  const href = useHref();
  const toast = useToast();
  const settings = useLearner((s) => s.settings);
  const savedWords = useLearner((s) => s.words);
  const clipSaved = useLearner((s) => s.savedClips.includes(clip.id));
  const touch = useMedia(TOUCH);
  const cues = useMemo(() => (Array.isArray(allCues) ? clipCues(allCues, clip) : []), [allCues, clip]);
  const [dict, setDict] = useState<Dict | null>(null);
  const [help, setHelp] = useState(false);
  const [wordsOpen, setWordsOpen] = useState(false);
  const box = useRef<HTMLDivElement>(null);
  const saved = useMemo(() => new Set(savedWords.map((x) => x.lemma)), [savedWords]);

  useEffect(() => {
    let live = true;
    loadDict(clip.videoId).then((d) => live && setDict(d));
    return () => {
      live = false;
    };
  }, [clip.videoId]);

  const player = usePlayer({
    videoId: clip.videoId,
    cues,
    duration: video.durationSec,
    startAt: clip.start,
    clip: { start: clip.start, end: clip.end },
    rate: settings.rate,
    autoPause: settings.autoPause,
    hooks: { onWatched: (sec) => update((s) => addWatched(s, sec, Date.now())) },
  });
  const { session, snap } = player;
  useEffect(() => {
    if (session && session.get().rate !== settings.rate) session.setRate(settings.rate);
  }, [session, settings.rate]);
  useEffect(() => {
    session?.setAutoPause(settings.autoPause);
  }, [session, settings.autoPause]);

  const sheet = useMedia(SHEET_MEDIA);
  const word = useWordLookup({ videoId: clip.videoId, cues, dict, session, box, phone: sheet });
  const noSubs = cues.length === 0;
  const off = snap.unavailable || player.failed;

  const toggleEn = () => patchSettings({ showEn: !settings.showEn });
  const toggleVi = () => patchSettings({ showVi: !settings.showVi });
  const toggleLoop = () => session?.setLoopClip(!snap.loopClip);
  const captions = () => {
    const on = settings.showEn || settings.showVi;
    patchSettings({ showEn: !on, showVi: !on });
  };
  const setRate = (r: number) => patchSettings({ rate: r });
  const cycleSpeed = () => setRate(SPEEDS[(SPEEDS.findIndex((s) => s === settings.rate) + 1) % SPEEDS.length]!);

  const onKey = useEffectEvent((e: KeyboardEvent) => {
    const move = clipKey(e, e.target);
    if (move) {
      e.preventDefault();
      go(move === 'prev' ? prev : next);
      return;
    }
    const a = keyAction(e, e.target);
    if (!a || !session) return;
    const fn: Record<typeof a, () => void> = {
      play: () => session.togglePlay(),
      // ← → change the sentence: an open word card closes first (its word is no longer on screen).
      prev: () => {
        word.close();
        session.prev();
      },
      next: () => {
        word.close();
        session.next();
      },
      loop: toggleLoop,
      autoPause: () => !noSubs && patchSettings({ autoPause: !settings.autoPause }),
      slower: () => setRate(stepSpeed(settings.rate, -1)),
      faster: () => setRate(stepSpeed(settings.rate, 1)),
      en: () => !noSubs && toggleEn(),
      vi: () => !noSubs && toggleVi(),
      save: () => word.canSave && word.save(),
      close: word.close,
      full: () => fullscreenOk() && toggleFullscreen(box.current!),
      theater: () => {},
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

  // ---------- words in the clip ----------

  const lemmas = dict ? clipWords(dict, cues, settings.level) : [];
  const unsaved = lemmas.filter((l) => !saved.has(l));
  const saveOne = (state: LearnerState, lemma: string) => saveWord(state, dict!, cues, clip.videoId, lemma);
  const toggleLemma = (lemma: string) => {
    const { state, result } = saveOne(learnerStore().get(), lemma);
    update(() => state);
    toast(
      result === 'full'
        ? { text: t.word.fullTitle, icon: 'bookmark' }
        : { text: result === 'saved' ? t.word.savedToast(lemma) : t.word.removedToast(lemma), icon: result === 'saved' ? 'bookmarkFill' : 'bookmark' },
    );
  };
  const saveRest = () => {
    let n = 0;
    let full = false;
    update((state) => {
      let s = state;
      for (const lemma of unsaved) {
        const r = saveOne(s, lemma);
        if (r.result === 'full') full = true;
        else n++;
        s = r.state;
      }
      return s;
    });
    toast(full && n === 0 ? { text: t.word.fullTitle, icon: 'bookmark' } : { text: t.clips.savedN(n), icon: 'bookmarkFill' });
  };

  const wordsCard = (
    <div className={`card ${k.words}`}>
      <div className="row">
        <h2 className={`grow ${k.h}`}>{t.clips.wordsInClip}</h2>
        {dict && <span className="cap">{lemmas.length}</span>}
      </div>
      {!dict ? (
        <div className="sk" style={{ height: 96, marginTop: 12 }} />
      ) : lemmas.length === 0 ? (
        <div className={w.empty}>{t.clips.noWords}</div>
      ) : (
        <>
          <div className={k.wchips}>
            {lemmas.map((l) => {
              const on = saved.has(l);
              return (
                <button
                  key={l}
                  type="button"
                  className={`${w.wchip} ${k.wchip} ${on ? k.on : ''}`}
                  aria-pressed={on}
                  aria-label={`${on ? t.word.remove : t.word.save}: ${l}`}
                  onClick={() => toggleLemma(l)}
                >
                  {on && <Icon name="bookmarkFill" size={13} />}
                  <span lang="en">{l}</span>
                  <span className={w.gloss} lang="vi">
                    {shortGloss(dict.entries[l]!.meaning)}
                  </span>
                </button>
              );
            })}
          </div>
          <div className="row" style={{ gap: 8, marginTop: 14, flexWrap: 'wrap' }}>
            {unsaved.length > 0 ? (
              <button type="button" className="btn primary sm" onClick={saveRest}>
                <Icon name="bookmark" size={15} />
                {unsaved.length < lemmas.length ? t.clips.saveOthers(unsaved.length) : t.clips.saveAll(unsaved.length)}
              </button>
            ) : (
              <span className="cap">{t.clips.allSaved}</span>
            )}
            {unsaved.length > 0 && unsaved.length < lemmas.length && <span className="cap">{t.clips.alreadySaved(lemmas.length - unsaved.length)}</span>}
          </div>
        </>
      )}
    </div>
  );

  // ---------- actions ----------

  const toggleSaveClip = () => {
    update((s) => toggleIn(s, 'savedClips', clip.id));
    toast({ text: clipSaved ? t.clips.clipRemoved : t.clips.clipSaved, icon: clipSaved ? 'bookmark' : 'bookmarkFill' });
  };
  const share = async () => {
    const url = `${window.location.origin}${href(`/clips/${clip.id}`)}`;
    const nav = navigator as Navigator & { share?: (d: ShareData) => Promise<void> };
    if (nav.share && touch) {
      await nav.share({ title: clip.title, text: t.clips.shareText(clip.title), url }).catch(() => {});
      return;
    }
    await navigator.clipboard?.writeText(url).catch(() => {});
    toast({ text: t.common.copied, icon: 'link' });
  };

  const fit = fitOf(clip.cefr || video.cefr, settings.level);
  const nextVideo = next && videoOf(library, next);
  const learn = (
    <LearnControls
      s={{
        rate: settings.rate,
        en: settings.showEn,
        vi: settings.showVi,
        loop: snap.loopClip,
        autoPause: settings.autoPause,
        index: snap.index,
        total: cues.length,
        noSubs,
        off,
        clip: true,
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
      extra={
        !phone && (
          <>
            <span className={k.vsep} />
            <button
              type="button"
              className={`lb sq ${clipSaved ? k.savedOn : ''}`}
              aria-pressed={clipSaved}
              aria-label={clipSaved ? t.clips.savedClip : t.clips.saveClip}
              onClick={toggleSaveClip}
            >
              <Icon name={clipSaved ? 'bookmarkFill' : 'bookmark'} size={16} />
              <span className="tooltip" aria-hidden="true">
                {clipSaved ? t.clips.savedClip : t.clips.saveClip}
              </span>
            </button>
            <button type="button" className="lb sq" aria-label={t.clips.share} onClick={share}>
              <Icon name="share" size={16} />
              <span className="tooltip" aria-hidden="true">
                {t.clips.share}
              </span>
            </button>
          </>
        )
      }
    />
  );

  const fromLine = (
    <>
      {video.channel.title} · {t.clips.fromAt(video.title, clock(clip.start))}
    </>
  );

  const failed = allCues === 'failed' && (
    <div className={w.panel} role="alert">
      {t.clips.loadFailed}{' '}
      <button type="button" className="btn tonal sm" onClick={retry}>
        <Icon name="refresh" size={15} />
        {t.common.retry}
      </button>
    </div>
  );

  const lines = (
    <div className={`card ${k.lines}`}>
      <div className="row" style={{ padding: '8px 16px 4px' }}>
        <h2 className={`grow ${k.h}`}>{t.clips.inThisClip}</h2>
        <span className="cap">{t.clips.lines(cues.length)}</span>
      </div>
      {allCues === null && <div className="sk" style={{ height: 120, margin: 16 }} />}
      {cues.map((c, i) => (
        <div key={c.i} className={`${k.line} ${i === snap.index ? k.cur : i < snap.index ? k.past : ''}`} data-cue={i}>
          <button type="button" className={`hit ${k.ts}`} onClick={() => session?.playSentence(i)} aria-label={t.clips.playLine(clock(c.s - clip.start))}>
            {clock(c.s - clip.start)}
          </button>
          <div className="grow">
            {settings.showEn && (
              <div className={k.en} lang="en">
                <Words line={c.en} cue={i} dict={dict} saved={saved} active={word.active} onWord={word.onWord} />
              </div>
            )}
            {settings.showVi && (
              <div className={k.vi} lang="vi">
                {c.vi}
              </div>
            )}
          </div>
        </div>
      ))}
    </div>
  );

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
      saved={saved}
      active={word.active}
      onWord={word.onWord}
      lookupOpen={word.open}
      theater={false}
      next={next && nextVideo && { href: href(`/clips/${next.id}`), title: next.title, videoId: next.videoId, label: t.clips.nextClip }}
      autoplay={settings.autoplay}
      onNext={() => go(next)}
    />
  );

  return (
    <div className={k.pane}>
      {playerEl}
      <div aria-hidden="true" style={{ height: word.push }} />
      {learn}
      {failed}
      {phone ? (
        <>
          <div className={k.mHead}>
            <h1 className={k.mTitle}>{clip.title}</h1>
            <div className={k.mMeta}>
              <Avatar name={video.channel.title} src={video.channel.thumbnailUrl} size={20} />
              <span className="cap">
                {video.channel.title} · <span className="lvl">{clip.cefr || video.cefr}</span> {t.common.fit[fit]}
              </span>
            </div>
          </div>
          <div className={k.mActs}>
            <button type="button" className="btn tonal grow" onClick={() => setWordsOpen(true)} disabled={!dict}>
              <Icon name="words" size={17} />
              {t.clips.wordsN(lemmas.length)}
            </button>
            <button type="button" className={`btn tonal grow ${clipSaved ? k.savedBtn : ''}`} aria-pressed={clipSaved} onClick={toggleSaveClip}>
              <Icon name={clipSaved ? 'bookmarkFill' : 'bookmark'} size={17} />
              {clipSaved ? t.clips.savedClip : t.clips.saveClip}
            </button>
            <button type="button" className="btn tonal grow" onClick={share}>
              <Icon name="share" size={17} />
              {t.common.share}
            </button>
          </div>
          {/* Phones have no ↑ ↓ column: the previous and next clip are one tap away here. */}
          <div className={k.mNav}>
            <button type="button" className="btn tonal grow" disabled={!prev} onClick={() => go(prev)}>
              <Icon name="arrowUp" size={17} />
              {t.clips.prevClip}
            </button>
            <button type="button" className="btn primary grow" disabled={!next} onClick={() => go(next)}>
              {t.clips.nextClip}
              <Icon name="arrowDown" size={17} />
            </button>
          </div>
          {next && nextVideo && <CompactItem video={nextVideo} clip={next} note={t.clips.next} className={k.mNext} onSelect={() => go(next)} />}
          {lines}
          <Link href={`${href(`/watch/${clip.videoId}`)}?t=${Math.floor(clip.start)}`} className={`btn tonal ${k.mFull}`}>
            <Icon name="arrowRight" size={16} />
            {t.clips.watchFull}
          </Link>
        </>
      ) : (
        <>
          <div className={k.head}>
            <div className="grow" style={{ minWidth: 0 }}>
              <h1 className={k.title}>{clip.title}</h1>
              <div className={k.meta}>
                <Link href={href(`/channel/${video.channel.id}`)} aria-label={video.channel.title}>
                  <Avatar name={video.channel.title} src={video.channel.thumbnailUrl} size={24} />
                </Link>
                <span className="clamp1">{fromLine}</span>
                <span>·</span>
                <span className="lvl">{clip.cefr || video.cefr}</span>
                <span className={k.fit}>{t.common.fit[fit]}</span>
              </div>
            </div>
            <Link href={`${href(`/watch/${clip.videoId}`)}?t=${Math.floor(clip.start)}`} className="btn tonal">
              <Icon name="arrowRight" size={16} />
              {t.clips.watchFull}
            </Link>
          </div>
          <div className={k.below}>
            {lines}
            {wordsCard}
          </div>
        </>
      )}
      {word.card}
      {help && <ShortcutsDialog onClose={() => setHelp(false)} />}
      {wordsOpen && (
        <Dialog label={t.clips.wordsInClip} onClose={() => setWordsOpen(false)} sheetOnPhone>
          {wordsCard}
        </Dialog>
      )}
    </div>
  );
}
