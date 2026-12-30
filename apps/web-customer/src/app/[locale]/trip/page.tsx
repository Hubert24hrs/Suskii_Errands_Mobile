import type { Metadata } from 'next';
import { notFound } from 'next/navigation';
import Image from 'next/image';
import { getDictionary, isLocale } from '@/lib/i18n';
import { PUBLIC_SITE_ORIGIN } from '@/lib/referralLink';
import { SharedTripClient } from './SharedTripClient';

type Params = { params: Promise<{ locale: string }> };

export async function generateMetadata({ params }: Params): Promise<Metadata> {
  const { locale } = await params;
  if (!isLocale(locale)) return {};
  const dict = await getDictionary(locale);
  return { title: dict.sharedTrip.title, robots: { index: false, follow: false } };
}

/**
 * The page a "Share live trip" link opens. Outside the app's layout on purpose: whoever opens it
 * was sent a link by a friend, and is asked neither to sign in nor to choose anything.
 */
export default async function SharedTripPage({ params }: Params) {
  const { locale } = await params;
  if (!isLocale(locale)) notFound();
  const dict = await getDictionary(locale);
  return (
    <>
      <header className="border-b border-outline bg-surface-raised dark:border-outline-dark dark:bg-surface-dark-raised">
        <div className="mx-auto flex h-16 w-full max-w-3xl items-center justify-between gap-md px-lg">
          <span className="flex items-center gap-sm text-title-large text-ink-primary dark:text-ink-dark-primary">
            <Image src="/brand/suskii_logo.webp" alt="" width={32} height={32} priority />
            {dict.header.appName}
          </span>
          <a
            href={PUBLIC_SITE_ORIGIN}
            className="text-label-large text-brand-primary hover:underline dark:text-brand-secondary"
          >
            {dict.sharedTrip.about}
          </a>
        </div>
      </header>
      <main className="mx-auto w-full max-w-3xl px-lg py-xxl">
        <SharedTripClient dict={dict} />
      </main>
    </>
  );
}
