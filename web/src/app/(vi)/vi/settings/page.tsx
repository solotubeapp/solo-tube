import { LibraryRoute, libraryMetadata } from '@/components/routes/LibraryRoute';

export const metadata = libraryMetadata('vi', 'settings');

export default function Page() {
  return <LibraryRoute page="settings" />;
}
