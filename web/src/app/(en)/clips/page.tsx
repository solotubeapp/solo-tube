import { ClipsRoute, clipsMetadata } from '@/components/routes/ClipsRoute';

export const generateMetadata = () => clipsMetadata(null, 'en');

export default function Page() {
  return <ClipsRoute id={null} />;
}
