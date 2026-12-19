import type { ReactNode } from 'react';
import { RootShell } from '@/components/RootShell';
import { baseMetadata } from '@/lib/catalog/metadata';

export { viewport } from '@/lib/catalog/metadata';
export const metadata = baseMetadata('en');

export default function EnglishRootLayout({ children }: { children: ReactNode }) {
  return <RootShell lang="en">{children}</RootShell>;
}
