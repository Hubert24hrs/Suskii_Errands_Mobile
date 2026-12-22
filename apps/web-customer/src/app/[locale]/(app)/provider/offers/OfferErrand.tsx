'use client';

import { useQuery } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import { catalogRepository, providerRepository } from '@/lib/repositories';
import type { JobStatus, OfferRequest } from '@/mocks/types';
import { formatMoney } from '@/components/MoneyText';
import { categoryLabel, fill, formatDateTime, mutedText, urgencyLabel } from '../_shared';

/** What the provider's offers are about. The pages stand without it when it cannot be read. */
export function useOfferErrands(options: { enabled?: boolean; refetchInterval?: number } = {}) {
  return useQuery({
    queryKey: ['provider', 'offers', 'requests'],
    queryFn: () => providerRepository.getMyOfferRequests(),
    ...options,
  });
}

/** Whether the customer of an accepted offer still has to pay. */
export const awaitsPayment = (status: JobStatus) => status === 'agreed' || status === 'payment_pending';

/** What an accepted offer waits for, or that nothing comes of it. Nothing once it is paid for. */
export function acceptedLine(dict: Dictionary, status: JobStatus): string | undefined {
  if (awaitsPayment(status)) return dict.provider.jobs.unpaid;
  return status === 'cancelled' || status === 'expired' ? dict.provider.jobs.fellThrough : undefined;
}

/** The errand an offer is on: the service, the first line of its words, when it is wanted and the
 * goods money. */
export function OfferErrand({ errand, dict }: { errand: OfferRequest; dict: Dictionary }) {
  const t = dict.provider;
  const categories = useQuery({ queryKey: ['catalog', 'categories'], queryFn: () => catalogRepository.getCategories() });
  const words = errand.description?.trim().split('\n')[0];
  return (
    <div className="flex min-w-0 flex-col gap-xs">
      <p className="text-label-large text-ink-secondary dark:text-ink-dark-secondary">
        {errand.customCategoryLabel ?? categoryLabel(dict, categories.data ?? [], errand.categoryId)}
      </p>
      {words ? (
        <p className="line-clamp-2 break-words text-body-large text-ink-primary dark:text-ink-dark-primary">{words}</p>
      ) : null}
      <p className={mutedText}>
        {errand.scheduledAt
          ? fill(t.feed.scheduledFor, { when: formatDateTime(errand.scheduledAt) })
          : `${dict.requests.detail.urgency}: ${urgencyLabel(dict, errand.urgency)}`}
      </p>
      {errand.itemFloat && errand.itemFloat.amountMinor > 0 ? (
        <p className={mutedText}>
          {fill(t.offers.goodsMoney, { amount: formatMoney(errand.itemFloat.amountMinor, errand.itemFloat.currency) })}
        </p>
      ) : null}
    </div>
  );
}
