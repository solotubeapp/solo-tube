import { LandingPage, landingMetadata } from '@/components/LandingPage';

export const revalidate = 3600;
export const metadata = landingMetadata('en');

export default function Home() {
  return <LandingPage locale="en" />;
}
