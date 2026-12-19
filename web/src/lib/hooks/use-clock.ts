'use client';

import { useSyncExternalStore } from 'react';

const TICK_MS = 30_000;
let now = 0;
const listeners = new Set<() => void>();
let timer: ReturnType<typeof setInterval> | null = null;

function subscribe(cb: () => void) {
  listeners.add(cb);
  if (!timer) {
    timer = setInterval(() => {
      now = Date.now();
      for (const l of [...listeners]) l();
    }, TICK_MS);
  }
  return () => {
    listeners.delete(cb);
    if (listeners.size === 0 && timer) {
      clearInterval(timer);
      timer = null;
    }
  };
}

function snapshot() {
  // Coarse: the same value for a whole tick, so React sees a stable snapshot.
  if (now === 0 || Date.now() - now >= TICK_MS) now = Date.now();
  return now;
}

/**
 * The current time for rendering day-based numbers (today's minutes, streak, lookups),
 * refreshed every 30 s; 0 on the server, where guest data is empty anyway.
 */
export function useClock(): number {
  return useSyncExternalStore(subscribe, snapshot, () => 0);
}

export function resetClockForTests() {
  now = 0;
  if (timer) clearInterval(timer);
  timer = null;
  listeners.clear();
}
