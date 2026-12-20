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
  // `mockOnly`: this page lists an account's promos and redeems a code to the account, and no
  // real backend can do either yet (lib/supabase/unavailableRepositories.ts: the list is always
  // empty and every code is refused). There it stays off whatever `promos` says. The code box
  // on the pay page does work on a real backend, and follows `promos` alone.
  return (
    <SwitchedPage feature="promos" mockOnly home={`/${locale}`}>
      <PromosClient dict={dict} />
    </SwitchedPage>
  );
}
