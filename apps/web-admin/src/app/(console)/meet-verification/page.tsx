import type { Metadata } from 'next';
import { dict } from '@/lib/i18n';
import { MeetVerificationClient } from './MeetVerificationClient';

export const metadata: Metadata = { title: dict.meetVerification.title };

export default function MeetVerificationPage() {
  return <MeetVerificationClient />;
}
