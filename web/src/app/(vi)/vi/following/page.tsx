import { LibraryRoute, libraryMetadata } from '@/components/routes/LibraryRoute';

export const metadata = libraryMetadata('vi', 'following');

export default function Page() {
  return <LibraryRoute page="following" />;
}
