import { render, type RenderOptions } from '@testing-library/react';
import type { ReactElement } from 'react';
import { I18nProvider, type Locale } from '@/i18n';
import { ToastProvider } from '@/components/ui/Toast';

/** Renders inside the providers the root layout gives every page. */
export function renderPage(ui: ReactElement, { locale = 'en', ...opts }: { locale?: Locale } & RenderOptions = {}) {
  return render(
    <I18nProvider locale={locale}>
      <ToastProvider>{ui}</ToastProvider>
    </I18nProvider>,
    opts,
  );
}

/** Makes `query` match (or not) for window.matchMedia until restored. */
export function mockMedia(match: (query: string) => boolean) {
  const prev = window.matchMedia;
  const listeners = new Set<() => void>();
  window.matchMedia = (query: string) =>
    ({
      matches: match(query),
      media: query,
      addEventListener: (_: string, l: () => void) => listeners.add(l),
      removeEventListener: (_: string, l: () => void) => listeners.delete(l),
    }) as unknown as MediaQueryList;
  return {
    change: (next: (query: string) => boolean) => {
      match = next;
      for (const l of [...listeners]) l();
    },
    restore: () => {
      window.matchMedia = prev;
    },
  };
}

export const router = () => (globalThis as unknown as { __router: Record<string, ReturnType<typeof vi.fn>> }).__router;
