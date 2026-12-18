import type { Metadata } from 'next';
import { NotFoundView } from '@/components/NotFoundView';
import { RootShell } from '@/components/RootShell';

export const metadata: Metadata = {
  title: 'Page not found · Solo Tube',
  robots: { index: false },
};

export default function GlobalNotFound() {
  return (
    <RootShell lang="en">
      <NotFoundView />
    </RootShell>
  );
}
