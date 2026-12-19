'use client';

import { Icon } from '@solotube/ui';
import type { ReactNode } from 'react';
import { useT } from '@/i18n';
import { useMedia } from '@/lib/hooks/use-media';
import { speedLabel } from '@/lib/player/rules';
import w from './Watch.module.css';

const TOUCH = '(hover: none), (pointer: coarse)';

function Btn({
  label,
  keys,
  children,
  pressed,
  disabled,
  className = '',
  onClick,
}: {
  label: string;
  keys: string;
  children: ReactNode;
  pressed?: boolean;
  disabled?: boolean;
  className?: string;
  onClick: () => void;
}) {
  // Touch screens have no keyboard to speak of: no key in the name.
  const touch = useMedia(TOUCH);
  return (
    <button
      type="button"
      className={`lb ${className}`}
      aria-label={touch ? label : `${label} (${keys})`}
      aria-pressed={pressed}
      disabled={disabled}
      onClick={onClick}
    >
      {children}
      <span className="tooltip" aria-hidden="true">
        {label}
        {keys.split(' ').map((k) => (
          <kbd key={k}>{k}</kbd>
        ))}
      </span>
    </button>
  );
}

export interface LearnState {
  rate: number;
  en: boolean;
  vi: boolean;
  loop: boolean;
  autoPause: boolean;
  index: number;
  total: number;
  /** No subtitles: everything but Speed is off. */
  noSubs: boolean;
  /** The video can't play: everything is off. */
  off: boolean;
  /** Clips: Loop repeats the whole clip, and works without subtitles too. */
  clip?: boolean;
}

export interface LearnActions {
  prev(): void;
  next(): void;
  speed(): void;
  en(): void;
  vi(): void;
  loop(): void;
  autoPause(): void;
  shortcuts(): void;
}

/**
 * The learning controls, one component everywhere (Watch, Clips): Prev · Next · Speed ·
 * EN · VI · Loop · Auto-pause (from 1000 px), the sentence counter and the shortcuts
 * button. Labels drop to icons at 1000-1299 px; phones get six equal pills.
 */
export function LearnControls({ s, on, extra }: { s: LearnState; on: LearnActions; extra?: ReactNode }) {
  const t = useT();
  const subsOff = s.noSubs || s.off;
  const loopOff = s.clip ? s.off : subsOff;
  return (
    <div className={w.lctl} role="toolbar" aria-label={t.watch.controls}>
      <Btn label={t.watch.prevLong} keys="←" className={w.wide} onClick={on.prev} disabled={s.off}>
        <Icon name="prev" size={15} />
        <span className={w.lbl}>{t.watch.prev}</span>
      </Btn>
      <Btn label={t.watch.nextLong} keys="→" className={w.wide} onClick={on.next} disabled={s.off}>
        <span className={w.lbl}>{t.watch.next}</span>
        <Icon name="next" size={15} />
      </Btn>
      <span className={w.lgap} />
      <Btn label={t.watch.speed} keys="[ ]" onClick={on.speed} disabled={s.off}>
        <span className={w.gaugeIc}>
          <Icon name="gauge" size={16} />
        </span>
        {speedLabel(s.rate)}
      </Btn>
      <Btn label={t.watch.en} keys="E" pressed={s.en && !subsOff} onClick={on.en} disabled={subsOff}>
        EN
      </Btn>
      <Btn label={t.watch.vi} keys="V" pressed={s.vi && !subsOff} onClick={on.vi} disabled={subsOff}>
        VI
      </Btn>
      <span className={w.lgap} />
      <Btn label={s.clip ? t.clips.loopLong : t.watch.loopLong} keys="R" pressed={s.loop && !loopOff} className={w.wide} onClick={on.loop} disabled={loopOff}>
        <Icon name="loop" size={16} />
        <span className={w.lbl}>{s.clip ? t.clips.loopLong : t.watch.loop}</span>
      </Btn>
      <Btn label={t.watch.autoPauseLong} keys="A" pressed={s.autoPause && !subsOff} className={`${w.wide} ${w.ap}`} onClick={on.autoPause} disabled={subsOff}>
        <Icon name="autopause" size={16} />
        <span className={w.lbl}>{t.watch.autoPause}</span>
      </Btn>
      <span className={`grow ${w.lspacer}`} />
      {!subsOff && s.total > 0 && <span className={w.cnt}>{t.watch.sentence(Math.max(1, s.index + 1), s.total)}</span>}
      <Btn label={t.watch.shortcuts} keys="?" className={`sq pt-mouse ${w.kb}`} onClick={on.shortcuts}>
        <Icon name="keyboard" size={18} />
      </Btn>
      {extra}
    </div>
  );
}
