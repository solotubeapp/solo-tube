import { ReviewRoute, wordsMetadata } from '@/components/routes/WordsRoute';

export const metadata = wordsMetadata('en', 'review');

export default function Page() {
  return <ReviewRoute />;
}
