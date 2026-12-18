import { vi } from '@/content/landing';
import { OG_SIZE, ogCard } from '@/lib/og';

export const alt = vi.meta.title;
export const size = OG_SIZE;
export const contentType = 'image/png';

export default function Image() {
  return ogCard({
    eyebrow: 'Phụ đề Anh + Việt',
    title: `${vi.hero.title} ${vi.hero.titleAccent}`,
    en: 'about learning to enjoy the journey',
    vi: 'là học cách tận hưởng hành trình',
  });
}
