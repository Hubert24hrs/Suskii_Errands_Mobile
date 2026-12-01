'use client';

// The reminder a provider who skipped their documents sees on the home page
// until they are sent (owner brief 2026-12-01). Mirrors
// apps/mobile/lib/features/provider/provider_verify_reminder.dart.

import Link from 'next/link';
import { useQuery } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { bootstrapRepository } from '@/lib/repositories';

export function ProviderVerifyReminder({ locale, dict }: { locale: Locale; dict: Dictionary }) {
  const bootstrap = useQuery({
    queryKey: ['bootstrap'],
    queryFn: () => bootstrapRepository.getBootstrap(),
    retry: false,
  });
  const user = bootstrap.data?.user;
  const status = user?.providerStatus ?? (user?.providerVerification === 'unverified' ? 'not_registered' : undefined);
  const shows =
    user?.signupRole === 'provider' &&
    (status === 'not_registered' || status === 'pending_verification' || status === 'rejected');
  if (!shows) return null;
  const t = dict.provider.kyc;
  const href = status === 'not_registered' ? `/${locale}/provider/onboarding` : `/${locale}/provider/verification`;
  return (
    <div
      data-testid="home-provider-reminder"
      className="mt-xl flex flex-wrap items-center justify-between gap-md rounded-lg border border-brand-primary/40 bg-surface-raised p-lg dark:bg-surface-dark-raised"
    >
      <div className="flex min-w-0 flex-col gap-xs">
        <p className="text-title-medium text-ink-primary dark:text-ink-dark-primary">{t.reminderTitle}</p>
        <p className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">{t.reminderBody}</p>
      </div>
      <Link href={href} className="text-label-large text-brand-primary hover:underline dark:text-brand-secondary">
        {t.reminderAction}
      </Link>
    </div>
  );
}
