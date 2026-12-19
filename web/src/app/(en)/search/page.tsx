import { SearchRoute, searchMetadata } from '@/components/routes/SearchRoute';

export const metadata = searchMetadata('en');

export default function Page() {
  return <SearchRoute />;
}
