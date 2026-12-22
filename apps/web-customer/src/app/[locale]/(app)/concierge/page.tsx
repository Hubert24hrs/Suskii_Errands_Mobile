import { notFound } from 'next/navigation';
import { getDictionary, isLocale, type Locale } from '@/lib/i18n';
import { SwitchedPage } from '@/components/FeatureSwitch';
import { ConciergeClient } from './ConciergeClient';

export default async function ConciergePage({
  params,
}: {
  params: Promise<{ locale: string }>;
}) {
  const { locale } = await params;
  if (!isLocale(locale)) notFound();
  const dict = await getDictionary(locale as Locale);
  return (
    <SwitchedPage feature="concierge.text" home={`/${locale}`}>
      <ConciergeClient locale={locale as Locale} dict={dict} />
    </SwitchedPage>
  );
}
