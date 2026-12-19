import { LibraryRoute, libraryMetadata } from '@/components/routes/LibraryRoute';

export const metadata = libraryMetadata('vi', 'library');

export default function Page() {
  return <LibraryRoute page="library" />;
}
