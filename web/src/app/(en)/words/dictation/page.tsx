import { DictationRoute, wordsMetadata } from '@/components/routes/WordsRoute';

export const metadata = wordsMetadata('en', 'dictation');

export default function Page() {
  return <DictationRoute />;
}
