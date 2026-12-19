import type { Metadata } from 'next';
import Link from 'next/link';
import styles from '@/components/LegalPage.module.css';
import { LegalPage } from '@/components/LegalPage';
import { config } from '@/lib/config';

export const metadata: Metadata = {
  title: 'Support',
  description: 'Get help with Solo Tube: sign-in, Premium and subscriptions, devices, subtitles and your account.',
  alternates: { canonical: '/support' },
};

export default function SupportPage() {
  const email = config.supportEmail;
  return (
    <LegalPage
      eyebrow="Help"
      title="Support"
      updated={null}
      intro={<p>We read every message. Most answers are below; if yours isn’t, write to us and we usually reply within one or two working days.</p>}
    >
      <div className={styles.callout}>
        <h2>Contact us</h2>
        <p>
          Email <a href={`mailto:${email}?subject=Solo%20Tube%20support`}>{email}</a>. To help us help you faster, include the email you signed in with, your
          device (for example iPhone 15, Galaxy S24 or Chrome on Windows), the app version from Profile → Settings, and a screenshot if something looks wrong.
          You can write in English or Vietnamese.
        </p>
      </div>

      <h2>Common questions</h2>
      <div className={styles.cards}>
        <section className={styles.cardItem}>
          <h3>I can’t sign in</h3>
          <p>
            Check that you use the same method as before (Google, Apple or email code). Email codes expire after a few minutes; request a new one and check your
            spam folder.
          </p>
        </section>
        <section className={styles.cardItem}>
          <h3>Premium isn’t showing</h3>
          <p>
            Sign in with the account you bought Premium on, then open Premium in the app and tap <strong>Restore purchase</strong>. Premium then also works in
            the web app.
          </p>
        </section>
        <section className={styles.cardItem}>
          <h3>Cancel or change a subscription</h3>
          <p>
            Subscriptions are managed by the store: on iPhone in{' '}
            <a href="https://apps.apple.com/account/subscriptions" rel="noopener" target="_blank">
              App Store subscriptions
            </a>
            , on Android in{' '}
            <a href="https://play.google.com/store/account/subscriptions" rel="noopener" target="_blank">
              Google Play subscriptions
            </a>
            .
          </p>
        </section>
        <section className={styles.cardItem}>
          <h3>Refunds</h3>
          <p>
            Purchases are processed by Apple or Google, so refunds are requested from them:{' '}
            <a href="https://reportaproblem.apple.com" rel="noopener" target="_blank">
              Apple
            </a>{' '}
            or{' '}
            <a href="https://support.google.com/googleplay/answer/2479637" rel="noopener" target="_blank">
              Google Play
            </a>
            .
          </p>
        </section>
        <section className={styles.cardItem}>
          <h3>“Too many devices”</h3>
          <p>Premium works on up to 3 devices. Go to Profile → Settings → Devices to sign one out, or keep using the new device on the free plan.</p>
        </section>
        <section className={styles.cardItem}>
          <h3>A subtitle or translation is wrong</h3>
          <p>Report it from the player’s menu while watching the video. Reports go straight to us and fixes reach every learner.</p>
        </section>
        <section className={styles.cardItem}>
          <h3>A video won’t play</h3>
          <p>
            The creator may have removed or restricted it on YouTube. Tell us from the player and we will hide it. Also check your connection and that YouTube
            isn’t blocked on your network.
          </p>
        </section>
        <section className={styles.cardItem}>
          <h3>Suggest a channel</h3>
          <p>Open Profile → Channel vote to suggest a YouTube channel and vote for the ones you want next. Winners are added every week.</p>
        </section>
      </div>

      <h2>Your account and data</h2>
      <p>
        You can delete your account and all learning data at any time; see <Link href="/delete-account">how to delete your account</Link>. Our{' '}
        <Link href="/privacy">Privacy Policy</Link> explains what we store and why, and our <Link href="/terms">Terms of Service</Link> cover subscriptions and
        fair use.
      </p>
      <p>
        Creators who want a video or channel removed from Solo Tube can email <a href={`mailto:${email}`}>{email}</a>; we act promptly.
      </p>
    </LegalPage>
  );
}
