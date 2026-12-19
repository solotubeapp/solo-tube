import type { Metadata, Viewport } from 'next';
import { config, SITE_NAME } from './config';
import { THEME_COLORS } from './theme-color';

export const viewport: Viewport = {
  // Dark is the site's default theme; RootShell's script follows the visitor's choice.
  themeColor: THEME_COLORS.dark,
  colorScheme: 'dark light',
};

/** Defaults for every page; pages override title, description, canonical and images. */
export function baseMetadata(locale: 'en' | 'vi'): Metadata {
  return {
    metadataBase: new URL(config.siteBase),
    title: { default: SITE_NAME, template: `%s · ${SITE_NAME}` },
    applicationName: SITE_NAME,
    openGraph: { siteName: SITE_NAME, type: 'website', locale: locale === 'vi' ? 'vi_VN' : 'en_US' },
    twitter: { card: 'summary_large_image' },
    formatDetection: { telephone: false, email: false, address: false },
  };
}
