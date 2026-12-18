import { en } from '@/content/landing';
import { OG_SIZE, ogCard } from '@/lib/og';

export const alt = en.meta.title;
export const size = OG_SIZE;
export const contentType = 'image/png';

export default function Image() {
  return ogCard({
    eyebrow: 'English + Vietnamese subtitles',
    title: `${en.hero.title} ${en.hero.titleAccent}`,
    en: 'about learning to enjoy the journey',
    vi: 'là học cách tận hưởng hành trình',
  });
}
