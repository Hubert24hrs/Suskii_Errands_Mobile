import { notFound } from 'next/navigation';
import { getDictionary, isLocale, type Locale } from '@/lib/i18n';
import { DisputeDetailClient } from './DisputeDetailClient';

export default async function DisputeDetailPage({
  params,
}: {
  params: Promise<{ locale: string; id: string }>;
}) {
  const { locale, id } = await params;
  if (!isLocale(locale)) notFound();
  const dict = await getDictionary(locale as Locale);
  return <DisputeDetailClient locale={locale as Locale} disputeId={id} dict={dict} />;
}
