import { LibraryRoute, libraryMetadata } from '@/components/routes/LibraryRoute';

export const metadata = libraryMetadata('vi', 'history');

export default function Page() {
  return <LibraryRoute page="history" />;
}
