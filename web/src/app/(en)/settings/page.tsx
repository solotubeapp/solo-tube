import { LibraryRoute, libraryMetadata } from '@/components/routes/LibraryRoute';

export const metadata = libraryMetadata('en', 'settings');

export default function Page() {
  return <LibraryRoute page="settings" />;
}
