'use client';

import { useCallback, useEffect, useLayoutEffect, useRef, useState, type ReactNode, type RefObject } from 'react';
import { createPortal } from 'react-dom';
import { useT } from '@/i18n';
import type { Cue } from '@/lib/catalog/types';
import { fetchJson } from '@/lib/data/client';
import type { PlayerSession } from '@/lib/player/session';
import { countLookup, FREE, lookupsToday, spendAiExplain, toggleWord, type LearnerState } from '@/lib/store/learner';
import { learnerStore, useLearner } from '@/lib/store/store';
import { lemmaOf, lookup, type Dict } from '@/lib/words/dict';
import { toExplains, type Explain } from '@/lib/words/explain';
import { normalizeWord, tokenize } from '@/lib/words/tokenize';
import { useToast } from '@/components/ui/Toast';
import type { WordHit } from './Player';
import { alsoAt, cardUnderVideo, placeWordCard, type Placement } from './watch-logic';
import { WordCard, type WordCardProps } from './WordCard';
import w from './Watch.module.css';

const update = (fn: (s: LearnerState) => LearnerState) => learnerStore().update(fn);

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

export interface WordLookup {
  /** The word open in the card, for the captions and the transcript to mark. */
  active: WordHit | null;
  open: boolean;
  /** The open word can be saved (S): a card is open and today's lookups aren't used up. */
  canSave: boolean;
  onWord(hit: WordHit, el: HTMLElement): void;
  close(): void;
  save(): void;
  /** The card: a popover by the word, or a bottom sheet on phones. */
  card: ReactNode;
  /** Room to leave under the player (px) while the card sits under the video (tablet portrait); 0 otherwise. */
  push: number;
}

/**
 * Word lookups on a player (Watch, Clips): a click on a word pauses playback and opens
 * the word card (meaning, pronunciation, save, "Also at", AI explain); closing it resumes.
 * `cues` are the lines on screen (a clip's own lines on Clips).
 */
export function useWordLookup({
  videoId,
  cues,
  dict,
  session,
  box,
  phone: phoneLayout,
}: {
  videoId: string;
  cues: readonly Cue[];
  dict: Dict | null;
  session: PlayerSession | null;
  box: RefObject<HTMLDivElement | null>;
  phone: boolean;
}): WordLookup {
  const t = useT();
  // In full screen only the player shows: the card is drawn inside it, as a popover.
  const full = useFullScreen(box);
  const phone = phoneLayout && !full;
  const toast = useToast();
  const { explains, onExplain } = useExplains(videoId);
  const [look, setLook] = useState<Lookup | null>(null);
  const [place, setPlace] = useState<Placement | null>(null);
  const [sheetTop, setSheetTop] = useState(0);
  // Card under the video (tablets in portrait): the page makes room for it instead of being covered.
  const [push, setPush] = useState(0);
  const card = useRef<HTMLDivElement>(null);
  const lookEl = useRef<HTMLElement | null>(null);
  const lookOpen = useRef(false);
  // The phone sheet has its own history entry, so the Back button (Android) closes it
  // instead of leaving the video.
  const backEntry = useRef(false);
  const usedToday = useLearner((s) => lookupsToday(s, Date.now()));
  const aiUsed = useLearner((s) => s.aiUsed);
  const words = useLearner((s) => s.words);

  const close = useCallback(() => {
    if (!lookOpen.current) return;
    lookOpen.current = false;
    if (backEntry.current) {
      backEntry.current = false;
      window.history.back();
    }
    session?.endLookup();
    lookEl.current?.focus?.({ preventScroll: true });
    setLook(null);
    setPlace(null);
    setPush(0);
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
        if (phone) {
          window.history.pushState(window.history.state, '');
          backEntry.current = true;
        }
      }
      setLook({ hit, word, lemma, limited: result === 'limit' });
    },
    [cues, dict, session, phone],
  );

  // Back while the sheet is open: its entry is already gone, just close.
  useEffect(() => {
    const onPop = () => {
      if (!backEntry.current) return;
      backEntry.current = false;
      close();
    };
    window.addEventListener('popstate', onPop);
    return () => window.removeEventListener('popstate', onPop);
  }, [close]);

  // Only called while a card is open.
  const save = useCallback(() => {
    const l = look!;
    const cue = cues[l.hit.cue]!;
    const { state, result } = toggleWord(learnerStore().get(), { lemma: l.lemma, word: l.word, videoId, t: cue.s, en: cue.en, vi: cue.vi }, Date.now());
    update(() => state);
    if (result === 'saved') toast({ text: t.word.savedToast(l.lemma), icon: 'bookmarkFill' });
    if (result === 'removed') toast({ text: t.word.removedToast(l.lemma), icon: 'bookmark' });
  }, [look, cues, videoId, toast, t]);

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
      setPush(!full && cardUnderVideo(pl.width, document.documentElement.clientWidth) ? c.offsetHeight + 20 : 0);
      setPlace(
        placeWordCard({
          player: { left: pl.left, top: pl.top, width: pl.width, height: pl.height },
          word: { left: a.left, top: a.top, width: a.width, height: a.height },
          captionsTop: caps ? caps.top : pl.bottom - 76,
          viewport: document.documentElement.clientWidth,
          card: { width: c.offsetWidth, height: c.offsetHeight },
          band: { top: (full ? 0 : headerBottom()) + 8, bottom: window.innerHeight - 12 },
          full,
        }),
      );
    };
    measure();
    // The captions slide up when the paused controls appear (0.2 s): measure again after.
    const again = setTimeout(measure, 260);
    // The card grows when a tip or an AI explanation opens: place it again so it never covers the word.
    const ro = new ResizeObserver(() => measure());
    ro.observe(card.current!);
    window.addEventListener('resize', measure);
    window.addEventListener('scroll', measure, true);
    return () => {
      clearTimeout(again);
      ro.disconnect();
      window.removeEventListener('resize', measure);
      window.removeEventListener('scroll', measure, true);
    };
  }, [look, phone, full, explains, box]);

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
      close();
    };
    document.addEventListener('pointerdown', onDown, true);
    return () => document.removeEventListener('pointerdown', onDown, true);
  }, [look, close]);

  const lookCue = look ? cues[look.hit.cue]! : null;
  const entry = look && dict ? lookup(dict, look.word) : null;
  const also = look && dict && entry ? alsoAt(cues, dict, look.lemma, look.hit.cue) : null;
  const explain: Explain | 'loading' | null = explains === 'loading' ? 'loading' : look && explains ? (explains.get(cues[look.hit.cue]!.i) ?? null) : null;
  const props: Omit<WordCardProps, 'variant'> | null =
    look && lookCue
      ? {
          word: look.word,
          entry,
          cue: lookCue,
          saved: words.some((x) => x.lemma === look.lemma),
          lookupsUsed: usedToday,
          limited: look.limited,
          full: words.length >= FREE.savedWords,
          also: also === null ? null : { index: also, at: cues[also]!.s },
          explain,
          aiLeft: Math.max(0, FREE.aiExplains - aiUsed),
          onClose: close,
          onSave: save,
          onAlso: (i: number) => {
            close();
            session?.playSentence(i);
          },
          onExplain,
        }
      : null;

  return {
    active: look?.hit ?? null,
    open: !!look,
    canSave: !!look && !look.limited,
    /** Room to leave under the video for the card (0 when it isn't there). */
    push,
    onWord,
    close,
    save,
    card: inside(
      full ? box.current : null,
      <CardHost phone={phone} place={place} sheetTop={sheetTop} cardRef={card} label={look ? t.word.card(look.word) : ''} props={props} />,
    ),
  };
}

/** Draws `node` inside `el` (the full-screen player), or in place. */
const inside = (el: HTMLElement | null, node: ReactNode) => (el ? createPortal(node, el) : node);

/** True while `box` is the full-screen element (only it, and what it holds, shows then). */
function useFullScreen(box: RefObject<HTMLElement | null>): boolean {
  const [full, setFull] = useState(false);
  useEffect(() => {
    const d = document as Document & { webkitFullscreenElement?: Element | null };
    const on = () => {
      const el = d.fullscreenElement ?? d.webkitFullscreenElement;
      setFull(!!el && el === box.current);
    };
    document.addEventListener('fullscreenchange', on);
    document.addEventListener('webkitfullscreenchange', on);
    return () => {
      document.removeEventListener('fullscreenchange', on);
      document.removeEventListener('webkitfullscreenchange', on);
    };
  }, [box]);
  return full;
}

/** Where the word card is a bottom sheet: phones, and phones turned sideways (short touch screens). */
export const SHEET_MEDIA = '(max-width: 699px), (max-height: 500px) and (pointer: coarse)';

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
        <div ref={cardRef} className={w.wsheet} role="dialog" aria-label={label} tabIndex={-1} data-sheet="">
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
        maxHeight: place?.maxHeight,
        ['--ax' as string]: `${place?.arrowX ?? 0}px`,
      }}
    >
      <WordCard variant="pop" {...props} />
    </div>
  );
}

/** Bottom of the sticky top bar (the word card never goes under it). */
function headerBottom(): number {
  return Math.max(0, document.querySelector('header')!.getBoundingClientRect().bottom);
}
