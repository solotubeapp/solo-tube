import type { Metadata } from 'next';
import { landing, type Locale } from '@/content/landing';
import { getFeatured } from '@/lib/catalog';
import { jsonLd, organizationJsonLd } from '@/lib/seo';
import { Footer } from './Footer';
import { Header } from './Header';
import { Landing } from './Landing';

export function landingMetadata(locale: Locale): Metadata {
  const t = landing[locale];
  const path = locale === 'vi' ? '/vi' : '/';
  return {
    title: { absolute: t.meta.title },
    description: t.meta.description,
    alternates: { canonical: path, languages: { en: '/', vi: '/vi', 'x-default': '/' } },
    openGraph: { title: t.meta.title, description: t.meta.description, url: path, type: 'website' },
    twitter: { title: t.meta.title, description: t.meta.description },
  };
}

export async function LandingPage({ locale }: { locale: Locale }) {
  const t = landing[locale];
  // The library row is a bonus: the landing page must render even if the API is down.
  const videos = await getFeatured(6).catch(() => []);
  return (
    <>
      <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: jsonLd(organizationJsonLd()) }} />
      <Header t={t} onLanding />
      <Landing t={t} videos={videos} />
      <Footer t={t} />
    </>
  );
}
