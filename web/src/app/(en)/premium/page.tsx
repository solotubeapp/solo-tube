import { PremiumRoute, premiumMetadata } from '@/components/routes/PremiumRoute';

export const metadata = premiumMetadata('en');

export default function Page() {
  return <PremiumRoute />;
}
