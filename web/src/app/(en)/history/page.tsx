import { LibraryRoute, libraryMetadata } from '@/components/routes/LibraryRoute';

export const metadata = libraryMetadata('en', 'history');

export default function Page() {
  return <LibraryRoute page="history" />;
}
