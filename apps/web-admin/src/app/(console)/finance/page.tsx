import type { Metadata } from 'next';
import { dict } from '@/lib/i18n';
import { FinanceClient } from './FinanceClient';

export const metadata: Metadata = { title: dict.finance.title };

export default function FinancePage() {
  return <FinanceClient />;
}
