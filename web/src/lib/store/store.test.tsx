import { act, render, screen } from '@testing-library/react';
import { emptyState, toggleIn } from './learner';
import { LearnerStore, learnerStore, resetLearnerStoreForTests, STORAGE_KEY, useLearner } from './store';

function memoryStorage(init: Record<string, string> = {}): Storage {
  const m = new Map(Object.entries(init));
  return {
    get length() {
      return m.size;
    },
    clear: () => m.clear(),
    getItem: (k) => m.get(k) ?? null,
    key: (i) => [...m.keys()][i] ?? null,
    removeItem: (k) => void m.delete(k),
    setItem: (k, v) => void m.set(k, v),
  };
}

afterEach(() => {
  resetLearnerStoreForTests();
  localStorage.clear();
});

describe('LearnerStore', () => {
  it('reads, updates, persists and notifies', () => {
    const storage = memoryStorage({ [STORAGE_KEY]: JSON.stringify({ follows: ['a'] }) });
    const store = new LearnerStore(storage);
    expect(store.get().follows).toEqual(['a']);
    const seen = vi.fn();
    const off = store.subscribe(seen);
    const before = store.get();
    expect(store.update((s) => s)).toBe(before);
    expect(seen).not.toHaveBeenCalled();
    store.update((s) => toggleIn(s, 'follows', 'b'));
    expect(seen).toHaveBeenCalledTimes(1);
    expect(JSON.parse(storage.getItem(STORAGE_KEY)!).follows).toEqual(['b', 'a']);
    store.reset();
    expect(store.get()).toEqual(emptyState());
    off();
    store.update((s) => toggleIn(s, 'follows', 'c'));
    expect(seen).toHaveBeenCalledTimes(2);
  });

  it('survives storage that throws or is missing', () => {
    const broken = {
      getItem: () => {
        throw new Error('x');
      },
      setItem: () => {
        throw new Error('full');
      },
    } as unknown as Storage;
    const store = new LearnerStore(broken);
    expect(store.get()).toEqual(emptyState());
    store.update((s) => toggleIn(s, 'follows', 'a'));
    expect(store.get().follows).toEqual(['a']);
    const none = new LearnerStore(null);
    none.update((s) => toggleIn(s, 'follows', 'a'));
    expect(none.get().follows).toEqual(['a']);
  });

  it('follows other tabs', () => {
    const store = new LearnerStore(memoryStorage());
    const seen = vi.fn();
    store.subscribe(seen);
    store.onStorage({ key: 'other', newValue: '{}' });
    expect(seen).not.toHaveBeenCalled();
    store.onStorage({ key: STORAGE_KEY, newValue: JSON.stringify({ follows: ['x'] }) });
    expect(store.get().follows).toEqual(['x']);
    expect(seen).toHaveBeenCalledTimes(1);
  });

  it('shares one store per page, wired to storage events', () => {
    const a = learnerStore();
    expect(learnerStore()).toBe(a);
    act(() => {
      window.dispatchEvent(new StorageEvent('storage', { key: STORAGE_KEY, newValue: JSON.stringify({ follows: ['t'] }) }));
    });
    expect(a.get().follows).toEqual(['t']);
    resetLearnerStoreForTests();
    resetLearnerStoreForTests();
    expect(learnerStore()).not.toBe(a);
  });

  it('falls back to no storage when localStorage is blocked', () => {
    const spy = vi.spyOn(window, 'localStorage', 'get').mockImplementation(() => {
      throw new Error('blocked');
    });
    const s = learnerStore();
    s.update((x) => toggleIn(x, 'follows', 'z'));
    expect(s.get().follows).toEqual(['z']);
    spy.mockRestore();
  });
});

describe('useLearner', () => {
  function Follows() {
    const follows = useLearner((s) => s.follows);
    return <p>{follows.join(',') || 'none'}</p>;
  }

  it('renders the slice and re-renders on change', () => {
    render(<Follows />);
    expect(screen.getByText('none')).toBeInTheDocument();
    act(() => void learnerStore().update((s) => toggleIn(s, 'follows', 'k')));
    expect(screen.getByText('k')).toBeInTheDocument();
  });
});
