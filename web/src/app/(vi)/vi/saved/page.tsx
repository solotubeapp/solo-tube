import { LibraryRoute, libraryMetadata } from '@/components/routes/LibraryRoute';

export const metadata = libraryMetadata('vi', 'saved');

export default function Page() {
  return <LibraryRoute page="saved" />;
}
