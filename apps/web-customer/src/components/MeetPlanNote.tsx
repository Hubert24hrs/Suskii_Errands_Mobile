'use client';

// Where a Meet profile or the whole account is deleted: a paid Meet plan goes on being charged,
// because only its store can stop it. Says nothing to anybody else, or when it cannot be read.

import { useQuery } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import { meetSubscriptionRepository } from '@/lib/repositories';

export function MeetPlanNote({ dict }: { dict: Dictionary }) {
  const t = dict.meetV5;
  const plans = useQuery({
    queryKey: ['meetV5', 'entitlements'],
    queryFn: () => meetSubscriptionRepository.getMyEntitlements(),
  });
  const plan = plans.data?.renewing;
  if (!plan) return null;
  return (
    <p data-testid="meet-plan-note" className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
      {t.deletePlan.replace('{store}', plan.store === 'app_store' ? t.storeApple : t.storePlay)}
    </p>
  );
}
