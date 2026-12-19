import { themeInitScript } from '@solotube/ui';
import { Inter } from 'next/font/google';
import type { ReactNode } from 'react';
import { I18nProvider, type Locale } from '@/i18n';
import { ToastProvider } from '@/components/ui/Toast';
import '../app/globals.css';

const inter = Inter({
  subsets: ['latin', 'vietnamese'],
  display: 'swap',
  variable: '--font-inter',
});

/** <html>/<body> shared by the English and Vietnamese root layouts. Dark is the default theme. */
export function RootShell({ lang, children }: { lang: Locale; children: ReactNode }) {
  return (
    <html lang={lang} className={`${inter.variable} t-dark`} suppressHydrationWarning>
      <body>
        {/* Blocking and first in <body>: applies a saved light theme before anything paints. */}
        <script dangerouslySetInnerHTML={{ __html: themeInitScript }} />
        <I18nProvider locale={lang}>
          <ToastProvider>{children}</ToastProvider>
        </I18nProvider>
      </body>
    </html>
  );
}
