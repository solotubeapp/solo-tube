'use client';

import { Logo } from '@solotube/ui';
import Link from 'next/link';
import { useEffect, useSyncExternalStore } from 'react';
import { noSubscribe } from '@/lib/store/store';

const onVi = () => /^\/vi(\/|$)/.test(window.location.pathname);

const TEXT = {
  en: {
    title: 'This page isn’t on Solo Tube',
    body: 'The link may be wrong, or the video was removed.',
    other: 'Trang này không có trên Solo Tube.',
    home: 'Home',
  },
  vi: {
    title: 'Trang này không có trên Solo Tube',
    body: 'Đường link có thể bị sai, hoặc video đã bị gỡ.',
    other: 'This page isn’t on Solo Tube.',
    home: 'Trang chủ',
  },
};

/**
 * 404 for any unknown address. The page is built once for every address, so it starts in
 * English and switches to Vietnamese (text, language and the first button) under /vi.
 */
export function NotFoundView() {
  const vi = useSyncExternalStore(noSubscribe, onVi, () => false);
  useEffect(() => {
    document.documentElement.lang = vi ? 'vi' : 'en';
  }, [vi]);
  const t = vi ? TEXT.vi : TEXT.en;
  const links = [
    { href: '/', text: TEXT.en.home, lang: 'en' },
    { href: '/vi', text: TEXT.vi.home, lang: 'vi' },
  ];
  if (vi) links.reverse();
  return (
    <main className="state" style={{ minHeight: '100vh', justifyContent: 'center' }}>
      <Logo size={72} title={null} />
      <h1 className="t">{t.title}</h1>
      <p className="d">
        {t.body}
        <br />
        <span className={vi ? '' : 'vi'} lang={vi ? 'en' : 'vi'}>
          {t.other}
        </span>
      </p>
      <div className="row" style={{ gap: 8, marginTop: 24 }}>
        {links.map((l, i) => (
          <Link key={l.href} href={l.href} hrefLang={l.lang} className={`btn ${i === 0 ? 'primary' : 'ghost'} lg`}>
            {l.text}
          </Link>
        ))}
      </div>
    </main>
  );
}
