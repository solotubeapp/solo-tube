'use client';

import { useSyncExternalStore } from 'react';
import { emptyState, parseState, type LearnerState } from './learner';

export const STORAGE_KEY = 'solotube.learner.v1';

type Listener = () => void;

/**
 * The learner document in memory, written through to localStorage and kept in step
 * across tabs (storage events). Storage can be missing or full (private mode): the
 * page then still works for this visit.
 */
export class LearnerStore {
  private state: LearnerState;
  private listeners = new Set<Listener>();

  constructor(private readonly storage: Storage | null) {
    this.state = parseState(this.read());
  }

  private read(): string | null {
    try {
      return this.storage?.getItem(STORAGE_KEY) ?? null;
    } catch {
      return null;
    }
  }

  get = (): LearnerState => this.state;

  subscribe = (l: Listener): (() => void) => {
    this.listeners.add(l);
    return () => this.listeners.delete(l);
  };

  /** Applies `fn` and saves; returns the new state. */
  update(fn: (s: LearnerState) => LearnerState): LearnerState {
    const next = fn(this.state);
    if (next === this.state) return next;
    this.state = next;
    try {
      this.storage?.setItem(STORAGE_KEY, JSON.stringify(next));
    } catch {
      // Full or blocked: kept for this visit only.
    }
    this.emit();
    return next;
  }

  /** Another tab changed the document. */
  onStorage = (e: Pick<StorageEvent, 'key' | 'newValue'>) => {
    if (e.key !== STORAGE_KEY) return;
    this.state = parseState(e.newValue);
    this.emit();
  };

  reset(): void {
    this.update(() => emptyState());
  }

  private emit() {
    for (const l of [...this.listeners]) l();
  }
}

function browserStorage(): Storage | null {
  try {
    return window.localStorage;
  } catch {
    return null;
  }
}

let shared: LearnerStore | null = null;

/** The page's store (one per tab). */
export function learnerStore(): LearnerStore {
  if (!shared) {
    shared = new LearnerStore(browserStorage());
    window.addEventListener('storage', shared.onStorage);
  }
  return shared;
}

/** Test hook: forget the shared store. */
export function resetLearnerStoreForTests(): void {
  if (shared) window.removeEventListener('storage', shared.onStorage);
  shared = null;
}

const SERVER_STATE = emptyState();

/** Subscribing on the server: nothing ever changes there. */
export const noSubscribe = (): (() => void) => () => {};

/**
 * The learner state, or a slice of it. The server render and the first client render
 * use the empty state, so guest data appears right after hydration without a mismatch.
 * `select` must return a part of the state or a primitive (not a new object), so React
 * can tell when it changed.
 */
export function useLearner<T>(select: (s: LearnerState) => T): T {
  const store = typeof window === 'undefined' ? null : learnerStore();
  const serverSnapshot = () => select(SERVER_STATE);
  return useSyncExternalStore(store ? store.subscribe : noSubscribe, store ? () => select(store.get()) : serverSnapshot, serverSnapshot);
}
