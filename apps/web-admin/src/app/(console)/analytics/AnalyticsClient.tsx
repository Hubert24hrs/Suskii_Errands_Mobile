'use client';

// Analytics console: metric + country selectors, a 30-day SVG series, and
// the read-only AI Admin Assistant in the demo. The backend has no assistant
// yet, so the panel is not offered there.

import { useEffect, useState } from 'react';
import { useRouter } from 'next/navigation';
import { useQuery } from '@tanstack/react-query';
import { codesInScope } from '@/lib/access';
import { ANALYTICS_COUNTRIES, ANALYTICS_METRICS, figureText } from '@/lib/analyticsSeries';
import { dict } from '@/lib/i18n';
import { formatMoney } from '@/lib/money';
import { analyticsRepository, usingRealBackend } from '@/lib/repositories';
import { StateBlock } from '@/components/StateBlock';
import { countryName, errorText, isSessionError, useAdminSession } from '../_shared';
import { AiAssistant } from './AiAssistant';
import { LineChart } from './LineChart';

const chipBase =
  'rounded-pill px-lg py-sm text-label-large transition-colors duration-normal ease-standard';
const chipOn = 'bg-brand-primary text-brand-on-primary';
const chipOff =
  'border border-outline text-ink-primary hover:bg-surface-muted dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted';

export function AnalyticsClient() {
  const router = useRouter();
  const [metric, setMetric] = useState(ANALYTICS_METRICS[0]);
  const sessionQuery = useAdminSession();
  // The server leaves out the rows of a country this person does not have, without a word, and a
  // day without a row reads as zero.
  const countries = codesInScope(ANALYTICS_COUNTRIES, sessionQuery.data?.admin.countryScope);
  const [picked, setPicked] = useState<string | null>(null);
  const country: string | undefined = picked ?? countries[0];

  const seriesQuery = useQuery({
    queryKey: ['analytics', 'series', metric, country],
    queryFn: () => analyticsRepository.getSeries(metric, country ?? ''),
    enabled: Boolean(sessionQuery.data) && country !== undefined,
    retry: false,
  });

  useEffect(() => {
    if (seriesQuery.error && isSessionError(seriesQuery.error)) {
      router.replace('/sign-in');
    }
  }, [seriesQuery.error, router]);

  return (
    <div className="flex flex-col gap-xl">
      <h1 className="text-headline-medium text-ink-primary dark:text-ink-dark-primary">
        {dict.analytics.title}
      </h1>

      <div className="flex flex-col gap-md">
        <div className="flex flex-wrap gap-sm" role="group" aria-label={dict.analytics.title}>
          {ANALYTICS_METRICS.map((m) => (
            <button
              key={m}
              type="button"
              aria-pressed={metric === m}
              onClick={() => setMetric(m)}
              className={`${chipBase} ${metric === m ? chipOn : chipOff}`}
            >
              {dict.analytics.metrics[m]}
            </button>
          ))}
        </div>
        <div className="flex flex-wrap gap-sm" role="group" aria-label={dict.directory.columns.country}>
          {countries.map((c) => (
            <button
              key={c}
              type="button"
              aria-pressed={country === c}
              onClick={() => setPicked(c)}
              className={`${chipBase} ${country === c ? chipOn : chipOff}`}
            >
              {countryName(c)}
            </button>
          ))}
        </div>
      </div>

      <section className="flex flex-col gap-md">
        <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
          {dict.analytics.seriesNote}
        </p>
        {sessionQuery.data && country === undefined ? (
          <StateBlock variant="empty" emptyTitle={dict.analytics.noOpenCountry} />
        ) : seriesQuery.isPending ? (
          <StateBlock variant="loading" />
        ) : seriesQuery.isError ? (
          <StateBlock
            variant="error"
            errorMessage={errorText(seriesQuery.error)}
            retryLabel={dict.common.retry}
            onRetry={() => void seriesQuery.refetch()}
          />
        ) : seriesQuery.data.points.length === 0 ? (
          <StateBlock variant="empty" emptyTitle={dict.common.emptyGeneric} />
        ) : (
          <LineChart
            points={seriesQuery.data.points}
            label={`${dict.analytics.metrics[metric]}, ${countryName(country ?? '')}`}
            format={(value) => figureText(seriesQuery.data, value, formatMoney)}
          />
        )}
      </section>

      {usingRealBackend ? null : <AiAssistant />}
    </div>
  );
}
