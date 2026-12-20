import { notFound } from 'next/navigation';
import { getDictionary, isLocale, type Locale } from '@/lib/i18n';
import { SwitchedPage } from '@/components/FeatureSwitch';
import { ReferralsClient } from './ReferralsClient';

export default async function ReferralsPage({
  params,
}: {
  params: Promise<{ locale: string }>;
}) {
  const { locale } = await params;
  if (!isLocale(locale)) notFound();
  const dict = await getDictionary(locale as Locale);
  return (
    <SwitchedPage feature="referrals" home={`/${locale}`}>
      <ReferralsClient dict={dict} />
    </SwitchedPage>
  );
}
