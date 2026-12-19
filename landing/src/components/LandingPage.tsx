import type { Metadata } from 'next';
import { copy, type Locale } from '@/content/landing';
import { config } from '@/lib/config';
import { libraryStats } from '@/lib/library';
import { baseMetadata } from '@/lib/metadata';
import { Footer } from './Footer';
import { Hero } from './Hero';
import { Nav } from './Nav';
import { Download, Faq, Features, How, Levels, Library, Pricing } from './Sections';

export function landingMetadata(locale: Locale): Metadata {
  const t = copy[locale];
  const path = locale === 'vi' ? '/vi' : '/';
  return {
    title: { absolute: t.meta.title },
    description: t.meta.description,
    alternates: { canonical: path, languages: { en: '/', vi: '/vi', 'x-default': '/' } },
    // Next replaces (not merges) the layout's openGraph, so repeat the site-wide fields.
    openGraph: { ...baseMetadata(locale).openGraph, title: t.meta.title, description: t.meta.description, url: path },
  };
}

/** schema.org: the product (a web app) and the organisation behind it. */
export function landingJsonLd(locale: Locale) {
  const t = copy[locale];
  return {
    '@context': 'https://schema.org',
    '@type': 'WebApplication',
    name: 'Solo Tube',
    url: config.appBase,
    applicationCategory: 'EducationalApplication',
    operatingSystem: 'Web, iOS, Android',
    inLanguage: locale,
    description: t.meta.description,
    offers: { '@type': 'Offer', price: '0', priceCurrency: 'VND' },
  };
}

const ld = (data: unknown) => JSON.stringify(data).replace(/</g, '\\u003c');

export async function LandingPage({ locale }: { locale: Locale }) {
  const t = copy[locale];
  const stats = await libraryStats();
  return (
    <>
      <Nav t={t} appBase={config.appBase} />
      <main id="main" tabIndex={-1}>
        <Hero t={t} appBase={config.appBase} />
        <Library t={t} stats={stats} />
        <Features t={t} />
        <How t={t} />
        <Levels t={t} />
        <Pricing t={t} appBase={config.appBase} apiBase={config.apiBase} />
        <Faq t={t} supportHref="/support" />
        <Download t={t} apiBase={config.apiBase} stores={{ ios: config.appStoreUrl, android: config.playStoreUrl }} />
      </main>
      <Footer t={t} appBase={config.appBase} supportEmail={config.supportEmail} />
      <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: ld(landingJsonLd(locale)) }} />
    </>
  );
}
