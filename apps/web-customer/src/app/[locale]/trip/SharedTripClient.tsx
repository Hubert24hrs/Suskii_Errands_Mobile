'use client';

import { useEffect, useState, type ReactNode } from 'react';
import { QueryClient, QueryClientProvider, useQuery } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import { safetyRepository } from '@/lib/repositories';
import {
  TRIP_IDLE_REFRESH_MS,
  TRIP_REFRESH_MS,
  openInMapsUrl,
  timeText,
  tripTokenFromHash,
} from '@/lib/sharedTrip';
import type { SharedTrip } from '@/mocks/types';
import { PositionAge } from '@/components/PositionAge';
import { StateBlock } from '@/components/StateBlock';
import { TripMap } from '@/components/TripMap';

const mutedClass = 'text-body-medium text-ink-secondary dark:text-ink-dark-secondary';

export function SharedTripClient({ dict }: { dict: Dictionary }) {
  // Its own client: this page stands outside the app's providers, which are about an account.
  const [client] = useState(() => new QueryClient());
  return (
    <QueryClientProvider client={client}>
      <SharedTripView dict={dict} />
    </QueryClientProvider>
  );
}

function SharedTripView({ dict }: { dict: Dictionary }) {
  const t = dict.sharedTrip;
  // undefined until the browser has been asked: the server never sees what follows the #.
  const [token, setToken] = useState<string | null | undefined>(undefined);
  useEffect(() => {
    const read = () => setToken(tripTokenFromHash(window.location.hash) ?? null);
    read();
    window.addEventListener('hashchange', read);
    return () => window.removeEventListener('hashchange', read);
  }, []);

  const trip = useQuery({
    queryKey: ['shared-trip', token],
    queryFn: () => safetyRepository.getSharedTrip(token as string),
    enabled: typeof token === 'string',
    // Ask without a connection too: only a refused question can say that this is not the latest.
    networkMode: 'always',
    // Stops by itself while the page is in the background, and asks at once on coming back.
    refetchInterval: (query) => (query.state.data ? TRIP_REFRESH_MS : TRIP_IDLE_REFRESH_MS),
    refetchOnWindowFocus: 'always',
    retry: 1,
  });

  let content: ReactNode;
  if (token === undefined || (token !== null && trip.isPending)) {
    content = <StateBlock variant="loading" />;
  } else if (trip.data) {
    content = <Trip trip={trip.data} stale={trip.isError} dict={dict} />;
  } else if (trip.isError && trip.data === undefined) {
    content = (
      <StateBlock
        variant="error"
        errorMessage={t.failed}
        retryLabel={dict.common.retry}
        onRetry={() => void trip.refetch()}
      />
    );
  } else {
    content = <StateBlock variant="empty" emptyTitle={t.nothingTitle} emptyBody={t.nothingBody} />;
  }

  return (
    <>
      <h1 className="text-headline-medium text-ink-primary dark:text-ink-dark-primary">{t.title}</h1>
      <p className={`mt-sm ${mutedClass}`}>{t.intro}</p>
      <div className="mt-xl">{content}</div>
      <p className={`mt-xxl ${mutedClass}`}>{t.worried}</p>
    </>
  );
}

function Trip({ trip, stale, dict }: { trip: SharedTrip; stale: boolean; dict: Dictionary }) {
  const t = dict.sharedTrip;
  const status = (t.statuses as Partial<Record<string, string>>)[trip.status];

  return (
    <div className="flex flex-col gap-lg">
      <p
        role="status"
        className="rounded-lg border border-outline bg-surface-raised p-lg text-title-medium text-ink-primary dark:border-outline-dark dark:bg-surface-dark-raised dark:text-ink-dark-primary"
      >
        {status ?? t.underWay}
      </p>
      {trip.provider ? (
        <>
          <TripMap places={{ provider: trip.provider, destination: trip.destination }} dict={dict} />
          <div className="flex flex-wrap items-center justify-between gap-md">
            <p className={mutedClass}>
              {trip.providerAt ? <PositionAge at={trip.providerAt} dict={dict} /> : null}
            </p>
            <a
              href={openInMapsUrl(trip.provider)}
              target="_blank"
              rel="noopener noreferrer"
              className="rounded-md border border-outline px-lg py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted"
            >
              {t.openInMaps}
            </a>
          </div>
        </>
      ) : (
        <p className={mutedClass}>{t.noPosition}</p>
      )}
      {stale ? (
        <p role="alert" className="text-body-medium text-warning dark:text-warning-dark">
          {t.offline}
        </p>
      ) : null}
      <p className={mutedClass}>{t.worksUntil.replace('{time}', timeText(trip.expiresAt))}</p>
    </div>
  );
}
