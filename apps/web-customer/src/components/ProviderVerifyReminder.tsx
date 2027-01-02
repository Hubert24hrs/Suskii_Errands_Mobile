'use client';

// The reminder a provider whose ID is not with staff yet sees on the home page (owner brief
// 2026-12-01). It names what is missing: on 28 December 2026 somebody sent the number of their ID, and
// nothing they saw here said that only the photo was wanted. The app's is
// apps/mobile/lib/features/provider/provider_verify_reminder.dart.

import Link from 'next/link';
import { useQuery } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import type { IdState } from '@/lib/idState';
import { idActionLabel, idStageBody, idStageLabel } from '@/lib/idWords';
import { KYC_REJECTED, noticeWords } from '@/lib/notices';
import { bootstrapRepository } from '@/lib/repositories';
import { useIdGlance } from '@/lib/useIdGlance';

/** What the card says about an ID that was begun, or undefined while it was not. */
function wordsFor(dict: Dictionary, id: IdState | undefined) {
  const action = id && idActionLabel(dict, id.stage);
  switch (id?.stage) {
    case 'photoMissing':
    case 'numberMissing':
      return { title: idStageLabel(dict, id.stage), body: idStageBody(dict, id), action };
    case 'numberRefused':
    case 'photoRefused':
    case 'bothRefused':
      return { ...noticeWords(dict, KYC_REJECTED), action };
    case 'expired':
      return { title: dict.provider.kyc.reminderTitle, body: idStageBody(dict, id), action };
    default:
      return undefined;
  }
}

export function ProviderVerifyReminder({ locale, dict }: { locale: Locale; dict: Dictionary }) {
  const bootstrap = useQuery({
    queryKey: ['bootstrap'],
    queryFn: () => bootstrapRepository.getBootstrap(),
    retry: false,
  });
  const user = bootstrap.data?.user;
  const status = user?.providerStatus ?? (user?.providerVerification === 'unverified' ? 'not_registered' : undefined);
  const begun = status === 'pending_verification' || status === 'rejected';
  const { id, reading } = useIdGlance(bootstrap.data?.countryPack, begun);
  const words = wordsFor(dict, id);
  // Whoever chose the provider's side at sign up is asked to begin. Whoever has begun an ID is told what
  // is missing, whatever they chose then. Nobody is asked for anything while staff have it all.
  const asked = user?.signupRole === 'provider' && (status === 'not_registered' || begun);
  const allThere = id?.stage === 'waiting' || id?.stage === 'verified';
  if (reading || (words === undefined && (!asked || allThere))) return null;
  const t = dict.provider.kyc;
  const href = status === 'not_registered' ? `/${locale}/provider/onboarding` : `/${locale}/provider/verification`;
  return (
    <div
      data-testid="home-provider-reminder"
      className="mt-xl flex flex-wrap items-center justify-between gap-md rounded-lg border border-brand-primary/40 bg-surface-raised p-lg dark:bg-surface-dark-raised"
    >
      <div className="flex min-w-0 flex-col gap-xs">
        <p className="text-title-medium text-ink-primary dark:text-ink-dark-primary">{words?.title ?? t.reminderTitle}</p>
        <p className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">{words?.body ?? t.reminderBody}</p>
      </div>
      <Link href={href} className="text-label-large text-brand-primary hover:underline dark:text-brand-secondary">
        {words?.action ?? t.reminderAction}
      </Link>
    </div>
  );
}
