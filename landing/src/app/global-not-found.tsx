// Globals first: this page is its own root, so the import order here is the CSS order.
import './globals.css';
import type { Metadata } from 'next';
import { NotFoundView } from '@/components/NotFoundView';
import { RootShell } from '@/components/RootShell';

export const metadata: Metadata = {
  title: 'Page not found · Solo Tube',
};

export { viewport } from '@/lib/metadata';

export default function GlobalNotFound() {
  return (
    <RootShell lang="en">
      <NotFoundView />
    </RootShell>
  );
}
