import { LandingPage, landingMetadata } from '@/components/LandingPage';

export const metadata = landingMetadata('vi');

export default function HomeVi() {
  return <LandingPage locale="vi" />;
}
