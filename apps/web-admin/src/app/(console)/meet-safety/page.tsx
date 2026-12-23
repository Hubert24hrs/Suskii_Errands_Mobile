import type { Metadata } from 'next';
import { dict } from '@/lib/i18n';
import { MeetSafetyClient } from './MeetSafetyClient';

export const metadata: Metadata = { title: dict.meetSafety.title };

export default function MeetSafetyPage() {
  return <MeetSafetyClient />;
}
