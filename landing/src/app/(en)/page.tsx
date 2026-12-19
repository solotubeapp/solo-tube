import { LandingPage, landingMetadata } from '@/components/LandingPage';

export const metadata = landingMetadata('en');

export default function Home() {
  return <LandingPage locale="en" />;
}
