import type { Metadata } from 'next';
import { messages, type Locale } from '@/i18n/messages';
import { getLibrary } from '@/lib/data/library';
import { PremiumView } from '@/components/premium/PremiumView';

export function premiumMetadata(locale: Locale): Metadata {
  const t = messages(locale);
  return {
    title: t.premium.title,
    description: t.premium.description,
    alternates: { canonical: locale === 'vi' ? '/vi/premium' : '/premium', languages: { en: '/premium', vi: '/vi/premium' } },
  };
}

export async function PremiumRoute() {
  return <PremiumView library={await getLibrary()} />;
}
