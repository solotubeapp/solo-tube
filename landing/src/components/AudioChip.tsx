'use client';

import { Icon } from '@solotube/ui';
import { useEffect, useRef, useState, type ReactNode } from 'react';

/** Plays one pronunciation clip; pressed while it plays. One shared player per page. */
let current: HTMLAudioElement | null = null;

export function AudioChip({ src, label, className, children }: { src: string; label: string; className?: string; children: ReactNode }) {
  const [playing, setPlaying] = useState(false);
  const audio = useRef<HTMLAudioElement | null>(null);

  useEffect(
    () => () => {
      audio.current?.pause();
    },
    [],
  );

  const play = () => {
    const a = (audio.current ??= new Audio(src));
    if (current && current !== a) current.pause();
    current = a;
    a.currentTime = 0;
    a.onended = () => setPlaying(false);
    a.onpause = () => setPlaying(false);
    setPlaying(true);
    a.play().catch(() => setPlaying(false));
  };

  return (
    <button type="button" className={className} aria-label={label} aria-pressed={playing} onClick={play}>
      <Icon name="speaker" size={13} />
      {children}
    </button>
  );
}
