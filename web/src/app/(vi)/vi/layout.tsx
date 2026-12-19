import type { ReactNode } from 'react';
import { RootShell } from '@/components/RootShell';
import { baseMetadata } from '@/lib/catalog/metadata';

export { viewport } from '@/lib/catalog/metadata';
export const metadata = baseMetadata('vi');

export default function VietnameseRootLayout({ children }: { children: ReactNode }) {
  return <RootShell lang="vi">{children}</RootShell>;
}
