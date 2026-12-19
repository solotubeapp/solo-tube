import { SearchRoute, searchMetadata } from '@/components/routes/SearchRoute';

export const metadata = searchMetadata('vi');

export default function Page() {
  return <SearchRoute />;
}
