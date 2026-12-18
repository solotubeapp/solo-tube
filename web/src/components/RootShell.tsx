import { Inter } from 'next/font/google';
import type { ReactNode } from 'react';
import type { Locale } from '@/content/landing';
import { themeInitScript } from './ThemeToggle';
import '../app/globals.css';

const inter = Inter({
  subsets: ['latin', 'vietnamese'],
  display: 'swap',
  variable: '--font-inter',
});

/** <html>/<body> shared by the English and Vietnamese root layouts. */
export function RootShell({ lang, children }: { lang: Locale; children: ReactNode }) {
  return (
    <html lang={lang} className={inter.variable} suppressHydrationWarning>
      <body>
        {/* Blocking and first in <body>: applies a saved theme before anything paints. */}
        <script dangerouslySetInnerHTML={{ __html: themeInitScript }} />
        {children}
      </body>
    </html>
  );
}
