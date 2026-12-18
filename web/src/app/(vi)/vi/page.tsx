import { LandingPage, landingMetadata } from '@/components/LandingPage';

export const revalidate = 3600;
export const metadata = landingMetadata('vi');

export default function HomeVi() {
  return <LandingPage locale="vi" />;
}
