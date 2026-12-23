'use client';

// /meet (design §7.1). With Meet v5 off for the account (or its state not
// available) this is today's meet-ups page, unchanged. With it on: Meet's
// profiles, chat and statuses are in the Android app (18+ surfaces are
// app-only, OD-39), meet-ups stay here, and somebody with a Meet profile
// gets a link to the account controls. No swiping on the web.

import Link from 'next/link';
import { useQuery } from '@tanstack/react-query';
import { PLAY_LISTING } from '@/lib/appLinks';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { meetAccessRepository } from '@/lib/repositories';
import { StateBlock } from '@/components/StateBlock';
import { EventsClient } from './events/EventsClient';
import { card, primaryButton, secondaryButton } from './_shared';

export function MeetLandingClient({ locale, dict }: { locale: Locale; dict: Dictionary }) {
  const state = useQuery({
    queryKey: ['meetV5', 'state'],
    queryFn: () => meetAccessRepository.getState(),
    retry: false,
  });
  if (state.isPending) {
    return (
      <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
        <StateBlock variant="loading" />
      </div>
    );
  }
  if (state.isLoadingError || !state.data.v5) return <EventsClient locale={locale} dict={dict} />;

  const t = dict.meetV5;
  return (
    <div className="mx-auto w-full max-w-3xl px-lg py-xxxl" data-testid="meet-landing">
      <h1 className="text-headline-medium text-ink-primary dark:text-ink-dark-primary">{t.landingTitle}</h1>
      <p className="mt-xs text-body-large text-ink-secondary dark:text-ink-dark-secondary">{t.landingBody}</p>
      <div className="mt-xl flex flex-wrap gap-md">
        <a href={PLAY_LISTING} className={primaryButton} rel="noopener noreferrer" data-testid="meet-get-app">
          {t.getApp}
        </a>
        {state.data.profile ? (
          <Link href={`/${locale}/meet/account`} className={secondaryButton} data-testid="meet-account-link">
            {t.accountCta}
          </Link>
        ) : null}
      </div>
      <div className={`mt-xl ${card}`}>
        <h2 className="text-title-large text-ink-primary dark:text-ink-dark-primary">{t.eventsTitle}</h2>
        <p className="mt-xs text-body-medium text-ink-secondary dark:text-ink-dark-secondary">{t.eventsBody}</p>
        <Link
          href={`/${locale}/meet/events`}
          className={`mt-lg inline-block ${secondaryButton}`}
          data-testid="meet-events-link"
        >
          {t.eventsCta}
        </Link>
      </div>
    </div>
  );
}
