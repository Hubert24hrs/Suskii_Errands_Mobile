import { notFound } from 'next/navigation';
import { getDictionary, isLocale, type Locale } from '@/lib/i18n';
import { CreateForm } from '../EventsClient';

export default async function MeetEventNewPage({
  params,
}: {
  params: Promise<{ locale: string }>;
}) {
  const { locale } = await params;
  if (!isLocale(locale)) notFound();
  const dict = await getDictionary(locale as Locale);
  return (
    <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
      <h1 className="mb-xl text-headline-medium text-ink-primary dark:text-ink-dark-primary">
        {dict.meet.create}
      </h1>
      <CreateForm locale={locale as Locale} dict={dict} />
    </div>
  );
}
