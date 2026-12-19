'use client';

import { Icon } from '@solotube/ui';
import { useEffect, useRef, useState, type KeyboardEvent } from 'react';
import { useT } from '@/i18n';
import type { Cue } from '@/lib/catalog/types';
import { stamp } from '@/lib/player/rules';
import type { Dict } from '@/lib/words/dict';
import { Words, type WordHit } from './Player';
import w from './Watch.module.css';

/**
 * Transcript: every line with its real start time, EN and VI. Clicking a line plays it,
 * clicking a word looks it up. "Follow along" keeps the current line in view; scrolling
 * by hand pauses that until "Jump to current".
 */
/** Keys that scroll the list itself (when it, not a line, has focus). */
const SCROLL_KEYS = new Set(['PageUp', 'PageDown', 'Home', 'End', ' ']);

export function Transcript({
  cues,
  index,
  showEn,
  showVi,
  onEn,
  onVi,
  followAlong,
  onFollow,
  dict,
  saved,
  active,
  onWord,
  onLine,
  loop,
  onLoop,
  touch,
  phone,
}: {
  cues: readonly Cue[];
  index: number;
  showEn: boolean;
  showVi: boolean;
  onEn(): void;
  onVi(): void;
  followAlong: boolean;
  onFollow(): void;
  dict: Dict | null;
  saved: ReadonlySet<string>;
  active: WordHit | null;
  onWord(hit: WordHit, el: HTMLElement): void;
  onLine(i: number): void;
  loop: boolean;
  onLoop(): void;
  touch: boolean;
  phone: boolean;
}) {
  const t = useT();
  const list = useRef<HTMLDivElement>(null);
  const [away, setAway] = useState(false);
  // One Tab stop for the whole list (the current line); ↑ ↓ move between lines.
  const [focusI, setFocusI] = useState<number | null>(null);
  const tabbable = focusI ?? index;
  const onListKey = (e: KeyboardEvent) => {
    if (SCROLL_KEYS.has(e.key) && e.target === e.currentTarget) setAway(true);
    const at = (e.target as HTMLElement).closest<HTMLElement>('[data-i]');
    if (!at || (e.key !== 'ArrowDown' && e.key !== 'ArrowUp')) return;
    e.preventDefault();
    e.stopPropagation();
    const n = Math.max(0, Math.min(cues.length - 1, Number(at.dataset.i) + (e.key === 'ArrowDown' ? 1 : -1)));
    setFocusI(n);
    list.current!.querySelector<HTMLElement>(`[data-i="${n}"] button`)!.focus();
  };

  useEffect(() => {
    if (!followAlong || away || index < 0) return;
    // Every cue has a line, and the index is always one of them.
    const el = list.current!.querySelector<HTMLElement>(`[data-i="${index}"]`)!;
    if (phone) {
      // The page scrolls on phones (the player is sticky): keep the line below the player.
      const playerBottom = document.querySelector('[data-state]')!.getBoundingClientRect().bottom;
      const r = el.getBoundingClientRect();
      if (r.top < playerBottom + 8 || r.bottom > window.innerHeight - 8) window.scrollBy({ top: r.top - playerBottom - 64, behavior: 'smooth' });
    } else {
      const box = list.current!;
      box.scrollTo({
        top: el.offsetTop - box.clientHeight / 3,
        behavior: 'smooth',
      });
    }
  }, [index, followAlong, away, phone]);

  return (
    <div className={w.tr}>
      <div className={w.trh}>
        <div className="grow">
          <div style={{ fontWeight: 700, fontSize: 15 }}>{t.watch.transcript}</div>
          <div className="cap">{touch ? t.watch.tapWord : t.watch.clickWord}</div>
        </div>
        <button type="button" className="lb" style={{ height: 36, fontSize: 12 }} aria-pressed={showEn} aria-label={t.watch.en} onClick={onEn}>
          EN
        </button>
        <button type="button" className="lb" style={{ height: 36, fontSize: 12 }} aria-pressed={showVi} aria-label={t.watch.vi} onClick={onVi}>
          VI
        </button>
      </div>
      <div className={w.trBar}>
        <button type="button" role="switch" aria-checked={followAlong} className={w.switchRow} onClick={onFollow}>
          {t.watch.followAlong}
          <i className={w.toggle} />
        </button>
        <span className="grow" />
        <span className="row" style={{ gap: 6 }}>
          <span className="w-saved" style={{ color: 'var(--t1)' }}>
            {t.watch.savedLegendWord}
          </span>
          = {t.watch.savedLegend}
        </span>
      </div>
      <div
        ref={list}
        className={w.trList}
        // Only what a person does stops following (the wheel, a swipe, the scrollbar, scroll keys),
        // never scroll events: our own smooth scrolls and line height changes fire those too.
        onPointerDown={(e) => e.target === e.currentTarget && setAway(true)}
        onWheel={() => setAway(true)}
        onTouchMove={() => setAway(true)}
        onKeyDown={onListKey}
        onBlur={(e) => !e.currentTarget.contains(e.relatedTarget) && setFocusI(null)}
      >
        {cues.map((c, i) => {
          const cls = i < index ? w.past : i === index ? w.cur : '';
          return (
            <div key={c.i} data-i={i} className={`${w.tline} ${cls}`} aria-current={i === index || undefined} onClick={() => onLine(i)}>
              <button
                type="button"
                className={w.ts}
                tabIndex={i === tabbable ? 0 : -1}
                aria-label={t.watch.playFrom(stamp(c.s))}
                onClick={(e) => (e.stopPropagation(), onLine(i))}
              >
                {stamp(c.s)}
              </button>
              <div className="grow">
                {showEn && (
                  <div className={w.ten} lang="en">
                    <Words line={c.en} cue={i} dict={dict} saved={saved} active={active} onWord={onWord} />
                  </div>
                )}
                {showVi && c.vi && (
                  <div className={w.tvi} lang="vi">
                    {c.vi}
                  </div>
                )}
              </div>
              {i === index && (
                <button
                  type="button"
                  className="ibtn"
                  style={{
                    color: loop ? 'var(--gt)' : 'var(--t2)',
                    alignSelf: 'center',
                    marginRight: -8,
                  }}
                  aria-label={t.watch.loopThis}
                  title={t.watch.loopThis}
                  aria-pressed={loop}
                  onClick={(e) => (e.stopPropagation(), onLoop())}
                >
                  <Icon name="loop" size={18} />
                </button>
              )}
            </div>
          );
        })}
      </div>
      {away && followAlong && index >= 0 && (
        <button type="button" className={`btn tonal sm ${w.jump}`} onClick={() => setAway(false)}>
          <Icon name="arrowDown" size={15} />
          {t.watch.jump}
        </button>
      )}
    </div>
  );
}
