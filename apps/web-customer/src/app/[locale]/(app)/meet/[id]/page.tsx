import { notFound, redirect } from 'next/navigation';
import { isLocale } from '@/lib/i18n';

// The 1.4.0 meet-up address, /meet/<id>, now lives under Events. Static
// segments (events, account) win over this one.
export default async function LegacyMeetupPage({
  params,
}: {
  params: Promise<{ locale: string; id: string }>;
}) {
  const { locale, id } = await params;
  if (!isLocale(locale) || !/^[A-Za-z0-9-]{1,64}$/.test(id)) notFound();
  redirect(`/${locale}/meet/events/${id}`);
}
