import { notFound } from 'next/navigation';
import { getDictionary, isLocale, type Locale } from '@/lib/i18n';
import { paymentIdFromReturn } from '@/lib/payReturn';
import { PayReturnClient } from './PayReturnClient';

/** Back from the gateway's hosted page: verify, then return to the job's payment page. */
export default async function PayReturnPage({
  params,
  searchParams,
}: {
  params: Promise<{ locale: string }>;
  searchParams: Promise<{ payment_id?: string | string[]; tx_ref?: string | string[] }>;
}) {
  const { locale } = await params;
  if (!isLocale(locale)) notFound();
  const dict = await getDictionary(locale as Locale);
  const paymentId = paymentIdFromReturn(await searchParams);
  return <PayReturnClient locale={locale as Locale} dict={dict} paymentId={paymentId} />;
}
