'use client';

import Link from 'next/link';
import { useQuery } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { providerRepository } from '@/lib/repositories';
import type { OfferRequest, UnpaidJob } from '@/mocks/types';
import { MoneyText } from '@/components/MoneyText';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';
import { card, errorText, mutedText, pageTitle, statusLabel, statusTone } from '../_shared';
import { OfferErrand, acceptedLine, useOfferErrands } from '../offers/OfferErrand';

/** A job in My jobs that waits for the customer's payment. */
export function UnpaidJobCard({
  job,
  errand,
  locale,
  dict,
}: {
  job: UnpaidJob;
  errand: OfferRequest;
  locale: Locale;
  dict: Dictionary;
}) {
  return (
    <Link
      href={`/${locale}/provider/jobs/${job.requestId}`}
      data-testid={`provider-job-${job.requestId}`}
      className={`${card} flex flex-col gap-sm transition-colors hover:border-brand-primary dark:hover:border-brand-secondary`}
    >
      <div className="flex items-start justify-between gap-sm">
        <OfferErrand errand={errand} dict={dict} />
        <StatusChip label={statusLabel(dict, errand.status)} tone={statusTone(errand.status)} />
      </div>
      <MoneyText
        amountMinor={job.agreedPrice.amountMinor}
        currency={job.agreedPrice.currency}
        className="text-body-large text-ink-primary dark:text-ink-dark-primary"
      />
      <p className="text-label-large text-brand-primary dark:text-brand-secondary">{dict.provider.jobs.unpaid}</p>
    </Link>
  );
}

/**
 * The job page while the errand cannot be read: the server closes it to its provider until the
 * customer has paid, and the page used to load for ever. Their own side of the job, the price
 * agreed, they may read. The page keeps looking for the errand meanwhile (`watchJob`).
 */
export function UnpaidJobPage({ jobId, locale, dict }: { jobId: string; locale: Locale; dict: Dictionary }) {
  const t = dict.provider;
  const agreed = useQuery({
    queryKey: ['provider', 'unpaid', jobId],
    queryFn: async () => (await providerRepository.getJobEarnings([jobId]))[0]?.price ?? null,
  });
  const errands = useOfferErrands({ refetchInterval: 30_000 });
  if (agreed.isLoadingError) {
    return (
      <StateBlock
        variant="error"
        errorMessage={errorText(dict, agreed.error)}
        retryLabel={dict.common.retry}
        onRetry={() => void agreed.refetch()}
      />
    );
  }
  if (agreed.isPending || (errands.isPending && errands.failureCount === 0)) return <StateBlock variant="loading" />;
  const errand = errands.data?.find((e) => e.requestId === jobId);
  const line = errand ? acceptedLine(dict, errand.status) : t.jobs.unpaid;
  return (
    <>
      <div className="flex flex-wrap items-center justify-between gap-md">
        <h1 className={pageTitle}>{t.execution.title}</h1>
        {errand ? <StatusChip label={statusLabel(dict, errand.status)} tone={statusTone(errand.status)} /> : null}
      </div>
      <Link href={`/${locale}/provider/jobs`} className="text-label-large text-brand-primary hover:underline dark:text-brand-secondary">
        {t.execution.back}
      </Link>
      {agreed.data === null ? (
        <StateBlock variant="error" errorMessage={dict.errors.ERR_JOB_NOT_FOUND} />
      ) : (
        <section className={`${card} flex flex-col gap-md`} data-testid="job-unpaid">
          {line ? <p className="text-body-large text-ink-primary dark:text-ink-dark-primary">{line}</p> : null}
          <div>
            <p className={mutedText}>{t.execution.agreedPrice}</p>
            <MoneyText
              amountMinor={agreed.data.amountMinor}
              currency={agreed.data.currency}
              className="text-title-large text-ink-primary dark:text-ink-dark-primary"
            />
          </div>
          {errand ? <OfferErrand errand={errand} dict={dict} /> : null}
        </section>
      )}
    </>
  );
}
