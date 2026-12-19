import { ReviewRoute, wordsMetadata } from '@/components/routes/WordsRoute';

export const metadata = wordsMetadata('vi', 'review');

export default function Page() {
  return <ReviewRoute />;
}
