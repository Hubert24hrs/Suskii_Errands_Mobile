import type { Metadata } from 'next';
import { dict } from '@/lib/i18n';
import { UserReportsClient } from './UserReportsClient';

export const metadata: Metadata = { title: dict.userReports.title };

export default function UserReportsPage() {
  return <UserReportsClient />;
}
