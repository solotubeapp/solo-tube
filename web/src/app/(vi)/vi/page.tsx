import type { Metadata } from 'next';
import { HomeRoute } from '@/components/routes/HomeRoute';

export const metadata: Metadata = { title: { absolute: 'Solo Tube – Học tiếng Anh qua video với phụ đề Anh + Việt' } };

export default function Page() {
  return <HomeRoute />;
}
