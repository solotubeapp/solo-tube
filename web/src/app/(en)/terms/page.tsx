import type { Metadata } from 'next';
import Link from 'next/link';
import { LegalPage } from '@/components/LegalPage';
import { config } from '@/lib/config';

export const metadata: Metadata = {
  title: 'Terms of Service',
  description: 'The terms for using Solo Tube, including the free plan, Premium subscriptions through the App Store and Google Play, and YouTube content.',
  alternates: { canonical: '/terms' },
};

const TOC = [
  { id: 'service', label: 'The service' },
  { id: 'accounts', label: 'Accounts' },
  { id: 'free', label: 'Free plan' },
  { id: 'premium', label: 'Premium subscriptions' },
  { id: 'youtube', label: 'YouTube content' },
  { id: 'use', label: 'Acceptable use' },
  { id: 'ip', label: 'Our content' },
  { id: 'disclaimers', label: 'Disclaimers and liability' },
  { id: 'termination', label: 'Termination' },
  { id: 'general', label: 'General' },
];

export default function TermsPage() {
  const email = config.supportEmail;
  return (
    <LegalPage
      eyebrow="Legal"
      title="Terms of Service"
      toc={TOC}
      intro={
        <p>
          These terms apply to the Solo Tube apps for iPhone and Android, the Solo Tube web app and this website (together, “Solo Tube”). By using Solo Tube you
          agree to them. If you do not agree, please do not use Solo Tube.
        </p>
      }
    >
      <h2 id="service">The service</h2>
      <p>
        Solo Tube is a language-learning tool. It plays public YouTube videos through the official YouTube embedded player and adds learning features: English
        and Vietnamese subtitles, word translations and pronunciation, saved words and flashcards, dictation, Clips, AI explanations, streaks and statistics.
      </p>
      <p>
        Subtitles, translations, dictionary entries and AI answers are generated with the help of automatic speech recognition and AI. We check their quality,
        but they can contain mistakes and are not a substitute for professional teaching or translation. Which videos are available can change at any time, for
        example when a creator removes or restricts a video.
      </p>

      <h2 id="accounts">Accounts</h2>
      <p>
        You can use Solo Tube as a guest or create an account with Google, Apple or an email code. You are responsible for activity on your account and for
        keeping access to your sign-in method secure. You must be at least 13 years old, and old enough to agree to these terms where you live or have a
        parent’s or guardian’s permission.
      </p>

      <h2 id="free">Free plan</h2>
      <p>
        The free plan includes unlimited videos and Clips and, at the time of writing, 20 word translations a day, 50 saved words, 5 dictation exercises a day
        and 5 AI explain questions. We may change free-plan limits; current limits are always shown in the app.
      </p>

      <h2 id="premium">Premium subscriptions</h2>
      <ul>
        <li>
          <strong>Where to buy.</strong> Premium is sold only inside the Solo Tube apps for iPhone and Android, as an auto-renewing subscription through the
          Apple App Store or Google Play. It is not sold on this website.
        </li>
        <li>
          <strong>Plans and prices.</strong> Premium is offered for 6 months (399.000đ) or 12 months (599.000đ). The price that applies is the one shown in the
          store at the time of purchase, in your local currency and including applicable taxes.
        </li>
        <li>
          <strong>Free trial.</strong> Eligible new subscribers get a 7-day free trial. Unless you cancel at least 24 hours before the trial ends, your store
          account is charged for the plan you chose when the trial ends.
        </li>
        <li>
          <strong>Renewal.</strong> Subscriptions renew automatically for the same period at the then-current price unless you turn off auto-renew at least 24
          hours before the end of the current period. Payment is charged to your Apple ID or Google account.
        </li>
        <li>
          <strong>Cancelling.</strong> Manage or cancel your subscription in your{' '}
          <a href="https://apps.apple.com/account/subscriptions" rel="noopener" target="_blank">
            App Store subscriptions
          </a>{' '}
          or{' '}
          <a href="https://play.google.com/store/account/subscriptions" rel="noopener" target="_blank">
            Google Play subscriptions
          </a>
          . Cancelling stops the next renewal; Premium stays active until the end of the period you paid for. Deleting the app or your Solo Tube account does
          not cancel a subscription.
        </li>
        <li>
          <strong>Refunds.</strong> Payments are processed by Apple or Google, and refunds are handled by them under their policies. We cannot issue refunds for
          store purchases ourselves.
        </li>
        <li>
          <strong>Devices.</strong> One Premium account can be used on up to 3 devices (apps or web browsers) at the same time. You can sign out a device
          remotely a limited number of times per month; devices unused for 60 days are removed automatically.
        </li>
        <li>
          <strong>Fair use.</strong> Unlimited features are for personal learning. To protect the service, automated or excessive use (for example of AI
          explain) may be rate-limited.
        </li>
        <li>
          <strong>Price changes.</strong> If we change the price of a plan, the store will notify you in advance as its rules require, and you can cancel before
          the new price applies.
        </li>
      </ul>

      <h2 id="youtube">YouTube content</h2>
      <p>
        Videos, titles, thumbnails and channel information belong to their creators and YouTube. Solo Tube does not host or download videos, and watching them
        is also subject to the{' '}
        <a href="https://www.youtube.com/t/terms" rel="noopener" target="_blank">
          YouTube Terms of Service
        </a>{' '}
        and the{' '}
        <a href="https://policies.google.com/privacy" rel="noopener" target="_blank">
          Google Privacy Policy
        </a>
        . Solo Tube is not affiliated with or endorsed by YouTube or Google. If you are a creator and want a video or channel removed from Solo Tube, email{' '}
        <a href={`mailto:${email}`}>{email}</a> and we will act promptly.
      </p>

      <h2 id="use">Acceptable use</h2>
      <p>You agree not to:</p>
      <ul>
        <li>copy, scrape, resell or redistribute subtitles, translations, dictionary entries or other Solo Tube content;</li>
        <li>get around free-plan limits, device limits or other technical protections, or share one Premium account beyond its device limit;</li>
        <li>reverse engineer the apps or interfere with the service, its servers or other users;</li>
        <li>use AI explain or other features to create unlawful, harmful or abusive content;</li>
        <li>submit channel suggestions, feedback or reports that are unlawful, misleading or infringe others’ rights.</li>
      </ul>

      <h2 id="ip">Our content</h2>
      <p>
        The Solo Tube apps, website, design, logo, subtitles, translations, dictionary entries and other content we create are owned by Solo Tube or its
        licensors. We give you a personal, non-transferable, non-exclusive licence to use them for your own non-commercial learning while you follow these
        terms. If you send us feedback or suggestions, we may use them without any obligation to you.
      </p>

      <h2 id="disclaimers">Disclaimers and limitation of liability</h2>
      <p>
        Solo Tube is provided “as is” and “as available”. To the extent permitted by law, we do not guarantee that it will be uninterrupted or error-free, that
        any video stays available, or any particular learning result. To the extent permitted by law, Solo Tube is not liable for indirect, incidental or
        consequential damages, and our total liability for any claim is limited to the amount you paid for Premium in the 12 months before the claim. Nothing in
        these terms limits rights you have under consumer protection law that cannot be limited by contract.
      </p>

      <h2 id="termination">Termination</h2>
      <p>
        You can stop using Solo Tube and <Link href="/delete-account">delete your account</Link> at any time. We may suspend or close accounts that break these
        terms or put the service or other users at risk. If we close your account without cause, we will tell you how to request a refund from the store for the
        unused part of a subscription where the store allows it.
      </p>

      <h2 id="general">General</h2>
      <p>
        We may update these terms as Solo Tube changes. We will post the new version here with a new date and tell you in the app about important changes;
        continuing to use Solo Tube after that means you accept them. These terms are governed by the laws of Vietnam, without prejudice to mandatory consumer
        protection rules of the country where you live. Our <Link href="/privacy">Privacy Policy</Link> explains how we handle your data. Questions? Email{' '}
        <a href={`mailto:${email}`}>{email}</a>.
      </p>
    </LegalPage>
  );
}
