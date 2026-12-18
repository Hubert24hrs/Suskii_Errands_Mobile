'use client';

import { useParams } from 'next/navigation';
import { ErrorScreen } from '@/components/ErrorScreen';
import errorPageEn, { type ErrorPageDictionary } from '@/lib/i18n/errorPage.en';

// One entry per locale in lib/i18n (English only for now).
const DICTIONARIES: Record<string, ErrorPageDictionary> = { en: errorPageEn };

export default function LocaleError({
  error,
  reset,
}: {
  error: Error & { digest?: string };
  reset: () => void;
}) {
  const { locale } = useParams<{ locale: string }>();
  return <ErrorScreen t={DICTIONARIES[locale] ?? errorPageEn} digest={error.digest} onRetry={reset} />;
}
