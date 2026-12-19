import '@testing-library/jest-dom/vitest';
import { cleanup } from '@testing-library/react';
import { afterEach, vi } from 'vitest';

afterEach(() => cleanup());

// next/font is a build-time transform; in tests it is a plain class name.
vi.mock('next/font/google', () => ({ Inter: () => ({ variable: 'font-inter', className: 'font-inter' }) }));

// Browser APIs jsdom lacks. Tests that need a matching query or a size set their own.
if (typeof window !== 'undefined' && !window.matchMedia) {
  window.matchMedia = (query: string) =>
    ({
      matches: false,
      media: query,
      onchange: null,
      addEventListener: () => {},
      removeEventListener: () => {},
      addListener: () => {},
      removeListener: () => {},
      dispatchEvent: () => false,
    }) as MediaQueryList;
}
if (typeof window !== 'undefined' && !('ResizeObserver' in window)) {
  (window as unknown as { ResizeObserver: unknown }).ResizeObserver = class {
    constructor(private cb: () => void) {}
    observe() {
      this.cb();
    }
    unobserve() {}
    disconnect() {}
  };
}

const router = { push: vi.fn(), replace: vi.fn(), back: vi.fn(), prefetch: vi.fn(), refresh: vi.fn(), forward: vi.fn() };
vi.mock('next/navigation', async (orig) => ({
  ...(await orig<typeof import('next/navigation')>()),
  useRouter: () => router,
  usePathname: () => (globalThis as { __pathname?: string }).__pathname ?? '/',
  useSearchParams: () => new URLSearchParams((globalThis as { __search?: string }).__search ?? ''),
}));
(globalThis as { __router?: typeof router }).__router = router;
afterEach(() => {
  for (const f of Object.values(router)) f.mockReset();
});
// jsdom has no scrolling: a stand-in so components can scroll things into view. Like current
// Chromium it returns a Promise, so an effect that hands it back to React fails here too.
if (typeof window !== 'undefined' && !Element.prototype.scrollIntoView)
  Element.prototype.scrollIntoView = (() => Promise.resolve()) as unknown as Element['scrollIntoView'];
