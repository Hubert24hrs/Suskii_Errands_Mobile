import { notFound } from 'next/navigation';
import { getDictionary, isLocale, type Locale } from '@/lib/i18n';
import { SwitchedPage } from '@/components/FeatureSwitch';
import { PromosClient } from './PromosClient';

export default async function PromosPage({
  params,
}: {
  params: Promise<{ locale: string }>;
}) {
  const { locale } = await params;
  if (!isLocale(locale)) notFound();
  const dict = await getDictionary(locale as Locale);
  return (
    <SwitchedPage feature="promos" home={`/${locale}`}>
      <PromosClient dict={dict} />
    </SwitchedPage>
  );
}
