import type { Metadata } from 'next';
import Link from 'next/link';
import styles from '@/components/LegalPage.module.css';
import { LegalPage } from '@/components/LegalPage';
import { config } from '@/lib/config';

export const metadata: Metadata = {
  title: 'Delete your account',
  description: 'How to delete your Solo Tube account and data, in the app or by email, and what is deleted.',
  alternates: { canonical: '/delete-account' },
};

export default function DeleteAccountPage() {
  const email = config.supportEmail;
  const subject = encodeURIComponent('Delete my Solo Tube account');
  return (
    <LegalPage
      eyebrow="Account"
      title="Delete your Solo Tube account"
      intro={<p>You can delete your account and data yourself, at any time, in a few seconds. You can also ask us to do it by email.</p>}
    >
      <div className={styles.callout}>
        <p>
          <strong>Have Premium?</strong> Deleting your account does not cancel your subscription. Cancel it first in your{' '}
          <a href="https://apps.apple.com/account/subscriptions" rel="noopener" target="_blank">
            App Store subscriptions
          </a>{' '}
          or{' '}
          <a href="https://play.google.com/store/account/subscriptions" rel="noopener" target="_blank">
            Google Play subscriptions
          </a>{' '}
          so you are not charged again.
        </p>
      </div>

      <h2>In the app (iPhone, Android or web)</h2>
      <ol className={styles.steps}>
        <li>Open Solo Tube and sign in to the account you want to delete.</li>
        <li>
          Go to <strong>Profile</strong> → <strong>Settings</strong>.
        </li>
        <li>
          In the Data section, tap <strong>Delete account and data</strong>.
        </li>
        <li>Confirm. Your account is deleted straight away and you are signed out on this device.</li>
      </ol>

      <h2>By email</h2>
      <p>
        If you can’t open the app, email <a href={`mailto:${email}?subject=${subject}`}>{email}</a> from the email address linked to your account, with the
        subject “Delete my Solo Tube account”. If you signed in with Apple using “Hide My Email”, tell us that address. We may ask you to confirm the request,
        then we delete the account within 30 days (usually much sooner) and reply when it’s done.
      </p>

      <h2>What gets deleted</h2>
      <ul>
        <li>your profile: email, name, sign-in identifiers, level, language and topics;</li>
        <li>saved words, flashcards and reviews, dictation results, streak and statistics;</li>
        <li>watch history and progress, saved videos and Clips, followed channels, channel votes;</li>
        <li>AI explain history, devices and push notification tokens.</li>
      </ul>

      <h2>What we keep</h2>
      <ul>
        <li>usage statistics in anonymised form, with your account identifier removed, so they can no longer be linked to you;</li>
        <li>purchase records that tax or accounting law requires us to keep, for the period it requires;</li>
        <li>data in backups, which are overwritten within 30 days.</li>
      </ul>
      <p>
        Guests (not signed in) keep their data only on their device: deleting the app or clearing the browser’s site data removes it. See our{' '}
        <Link href="/privacy">Privacy Policy</Link> for details.
      </p>
    </LegalPage>
  );
}
