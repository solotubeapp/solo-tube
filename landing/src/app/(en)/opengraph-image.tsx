import { en } from '@/content/landing';
import { OG_SIZE, ogCard } from '@/lib/og';

export const dynamic = 'force-static';
export const alt = en.meta.title;
export const size = OG_SIZE;
export const contentType = 'image/png';

export default function Image() {
  return ogCard({ eyebrow: en.meta.ogEyebrow, title: en.hero.title, en: 'Singapore doesn’t have resources', vi: 'Singapore không hề có tài nguyên' });
}
