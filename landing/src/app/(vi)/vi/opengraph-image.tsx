import { vi } from '@/content/landing';
import { OG_SIZE, ogCard } from '@/lib/og';

export const dynamic = 'force-static';
export const alt = vi.meta.title;
export const size = OG_SIZE;
export const contentType = 'image/png';

export default function Image() {
  return ogCard({ eyebrow: vi.meta.ogEyebrow, title: vi.hero.title, en: 'Singapore doesn’t have resources', vi: 'Singapore không hề có tài nguyên' });
}
