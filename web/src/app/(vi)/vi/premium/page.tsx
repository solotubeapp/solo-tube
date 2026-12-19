import { PremiumRoute, premiumMetadata } from '@/components/routes/PremiumRoute';

export const metadata = premiumMetadata('vi');

export default function Page() {
  return <PremiumRoute />;
}
