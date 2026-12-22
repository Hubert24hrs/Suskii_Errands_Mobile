'use client';

import { useQuery } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { providerRepository } from '@/lib/repositories';
import { currentOffers } from '@/mocks/types';
import { StateBlock } from '@/components/StateBlock';
import { ProviderPage, errorText, pageTitle } from '../_shared';
import { useOfferErrands } from './OfferErrand';
import { ProviderOfferCard } from './ProviderOfferCard';

/**
 * The provider's negotiations, one card per thread: answered (`countered`)
 * rows are history and are not shown.
 */
export function MyOffersClient({ locale, dict }: { locale: Locale; dict: Dictionary }) {
  const t = dict.provider;
  // Read again while the page is open: customers answer meanwhile.
  const offers = useQuery({
    queryKey: ['provider', 'offers'],
    queryFn: () => providerRepository.getMyOffers(),
    refetchInterval: 15_000,
  });
  const current = offers.data ? currentOffers(offers.data) : [];
  const errands = useOfferErrands({ refetchInterval: 30_000 }).data;

  return (
    <ProviderPage locale={locale} dict={dict}>
      <h1 className={pageTitle}>{t.offers.title}</h1>
      {offers.isPending ? (
        <StateBlock variant="loading" />
      ) : offers.isLoadingError ? (
        <StateBlock
          variant="error"
          errorMessage={errorText(dict, offers.error)}
          retryLabel={dict.common.retry}
          onRetry={() => void offers.refetch()}
        />
      ) : current.length === 0 ? (
        <StateBlock variant="empty" emptyTitle={t.offers.empty} />
      ) : (
        <ul className="flex flex-col gap-md" data-testid="my-offers">
          {current.map((offer) => (
            <li key={offer.id}>
              <ProviderOfferCard
                offer={offer}
                dict={dict}
                errand={errands?.find((e) => e.requestId === offer.requestId)}
                jobHref={`/${locale}/provider/jobs/${offer.requestId}`}
              />
            </li>
          ))}
        </ul>
      )}
    </ProviderPage>
  );
}
