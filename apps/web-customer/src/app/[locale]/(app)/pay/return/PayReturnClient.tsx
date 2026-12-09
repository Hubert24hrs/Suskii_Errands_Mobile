'use client';

import { useEffect, useState } from 'react';
import Link from 'next/link';
import { useRouter } from 'next/navigation';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { recallPayReturn } from '@/lib/payReturn';
import { paymentRepository } from '@/lib/repositories';
import type { PaymentVerification } from '@/mocks/types';

/**
 * "I'm back from the payment page". The server asks the gateway now rather
 * than waiting for the webhook (throttled, so asking on every return is
 * safe), then the customer goes back to the job's payment page, which
 * watches the payment for the authoritative status. The client never marks a
 * payment successful.
 */
export function PayReturnClient({
  locale,
  dict,
  paymentId,
}: {
  locale: Locale;
  dict: Dictionary;
  paymentId?: string;
}) {
  const t = dict.payout.payReturn;
  const router = useRouter();
  const [outcome, setOutcome] = useState<PaymentVerification | 'unknown' | null>(null);

  useEffect(() => {
    let cancelled = false;
    const remembered = recallPayReturn();
    const id = paymentId ?? remembered?.paymentId;
    const jobId = remembered && remembered.paymentId === id ? remembered.jobId : undefined;
    void (async () => {
      let result: PaymentVerification | undefined;
      if (id) {
        try {
          result = await paymentRepository.verifyPayment(id);
        } catch {
          // The payment page's watch is the source of truth either way.
        }
      }
      if (cancelled) return;
      // Under review stays here: the payment page would ask again within the
      // server's throttle window, and that answer leaves the flag out.
      if (jobId && !result?.underReview) {
        router.replace(`/${locale}/requests/${jobId}/pay`);
        return;
      }
      setOutcome(result ?? 'unknown');
    })();
    return () => {
      cancelled = true;
    };
  }, [locale, paymentId, router]);

  const message =
    outcome === null
      ? t.body
      : outcome === 'unknown'
        ? t.unknown
        : outcome.status === 'held'
          ? t.held
          : outcome.underReview
            ? dict.payment.underReviewBody
            : outcome.status === 'pending'
              ? t.pending
              : outcome.status === 'failed'
                ? t.notCompleted
                : t.unknown;

  return (
    <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
      <section className="rounded-lg border border-outline bg-surface-raised p-xl text-center dark:border-outline-dark dark:bg-surface-dark-raised">
        <h1 className="text-title-large text-ink-primary dark:text-ink-dark-primary">{t.title}</h1>
        <p
          role="status"
          className="mt-sm text-body-large text-ink-primary dark:text-ink-dark-primary"
          aria-busy={outcome === null}
        >
          {message}
        </p>
        {outcome === null ? null : (
          <Link
            href={`/${locale}/requests`}
            className="mt-lg inline-block rounded-md bg-brand-primary px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong"
          >
            {t.toRequests}
          </Link>
        )}
      </section>
    </div>
  );
}
