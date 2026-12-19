import { LibraryRoute, libraryMetadata } from '@/components/routes/LibraryRoute';

export const metadata = libraryMetadata('en', 'saved');

export default function Page() {
  return <LibraryRoute page="saved" />;
}
