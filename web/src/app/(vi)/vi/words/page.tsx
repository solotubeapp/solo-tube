import { WordsRoute, wordsMetadata } from '@/components/routes/WordsRoute';

export const metadata = wordsMetadata('vi', 'words');

export default function Page() {
  return <WordsRoute />;
}
