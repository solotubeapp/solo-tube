import { DictationRoute, wordsMetadata } from '@/components/routes/WordsRoute';

export const metadata = wordsMetadata('vi', 'dictation');

export default function Page() {
  return <DictationRoute />;
}
