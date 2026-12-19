import { WordsRoute, wordsMetadata } from '@/components/routes/WordsRoute';

export const metadata = wordsMetadata('en', 'words');

export default function Page() {
  return <WordsRoute />;
}
