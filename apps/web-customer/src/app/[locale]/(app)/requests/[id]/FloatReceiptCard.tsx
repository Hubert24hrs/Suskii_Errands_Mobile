'use client';

// The customer's side of the item float (D4, OD-04): the receipt the provider filed, to approve,
// and a request for more when the goods cost more than the float, to approve or decline. An
// approved top-up is paid on the request's payment page; nothing is charged without that.

import { useRef, useState } from 'react';
import Link from 'next/link';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import { RECEIPT_BUCKETS } from '@/lib/privateObjects';
import { itemFloatRepository } from '@/lib/repositories';
import { serverNow } from '@/lib/serverClock';
import type { JobRequest, JobStatus, Money } from '@/mocks/types';
import { MoneyText, formatMoney } from '@/components/MoneyText';
import { PrivateImage } from '@/components/PrivateImage';
import { errorText, formatDateTime } from '../_shared';

/** From payment to the end of the job: the float is held, and the receipt settles it. */
export const FLOAT_CARD_STATES: ReadonlySet<JobStatus> = new Set([
  'paid_held',
  'assigned',
  'en_route',
  'arrived',
  'in_progress',
  'completed_by_provider',
  'confirmed',
  'settlement_pending',
  'settled',
  'closed',
  'disputed',
]);

/** respond_float_top_up answers only while the job is in one of these. */
const TOP_UP_ANSWERABLE: ReadonlySet<JobStatus> = new Set(['in_progress', 'completed_by_provider', 'confirmed']);

/** Where approving the receipt still means something: before the float is settled. */
const RECEIPT_APPROVABLE: ReadonlySet<JobStatus> = new Set([
  'in_progress',
  'completed_by_provider',
  'confirmed',
  'settlement_pending',
]);

function money(m: Money): string {
  return formatMoney(m.amountMinor, m.currency);
}

function fill(template: string, values: Record<string, string | number>): string {
  return template.replace(/\{(\w+)\}/g, (match, key: string) => (key in values ? String(values[key]) : match));
}

const primary =
  'rounded-md bg-brand-primary px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50';
const secondary =
  'rounded-md border border-outline px-xl py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted disabled:opacity-50 dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted';
const body = 'text-body-medium text-ink-primary dark:text-ink-dark-primary';
const muted = 'text-body-small text-ink-secondary dark:text-ink-dark-secondary';

function Row({ label, value, testId }: { label: string; value: Money; testId: string }) {
  return (
    <div className="flex flex-wrap justify-between gap-md py-xs" data-testid={testId}>
      <span className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">{label}</span>
      <MoneyText amountMinor={value.amountMinor} currency={value.currency} className={body} />
    </div>
  );
}

export function FloatReceiptCard({
  job,
  float,
  locale,
  dict,
  autoApproveHours,
  onUpdated,
}: {
  job: JobRequest;
  float: Money;
  locale: Locale;
  dict: Dictionary;
  autoApproveHours?: number;
  /** The job as the server left it, so the card does not wait for the next poll. */
  onUpdated: (job: JobRequest) => void;
}) {
  const t = dict.requests.floatReceipt;
  const receipt = job.floatReceipt;
  const topUp = job.floatTopUp;
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [armed, setArmed] = useState<'approveReceipt' | 'declineTopUp' | null>(null);
  // One key per intent, reused on retry and dropped once it lands. Approving and declining the
  // same top-up are two intents: the server would refuse one key carrying both answers.
  const keys = useRef<Record<string, string>>({});
  const keyFor = (intent: string) => (keys.current[intent] ??= newIdempotencyKey());

  async function act(intent: string, run: (key: string) => Promise<JobRequest>) {
    setBusy(true);
    setError(null);
    try {
      const updated = await run(keyFor(intent));
      delete keys.current[intent];
      setArmed(null);
      onUpdated(updated);
    } catch (e) {
      setError(errorText(dict, e));
    } finally {
      setBusy(false);
    }
  }

  const topUpOpen = topUp?.status === 'requested' || topUp?.status === 'approved';
  const topUpLapsed =
    topUp?.status === 'expired' ||
    (topUp?.status === 'requested' && topUp.respondBy.getTime() <= serverNow().getTime());
  const canAnswer =
    topUp?.status === 'requested' && !topUpLapsed && TOP_UP_ANSWERABLE.has(job.status);
  const paidExtra = topUp?.status === 'paid' ? topUp.amount : undefined;
  const heldTotal = float.amountMinor + (paidExtra?.amountMinor ?? 0);
  const unused =
    receipt === undefined
      ? undefined
      : { amountMinor: Math.max(0, heldTotal - receipt.spent.amountMinor), currency: float.currency };
  const payTotal = topUp?.payment?.total ?? topUp?.amount;

  return (
    <section
      className="mt-xxl rounded-lg border border-outline bg-surface-raised p-xl dark:border-outline-dark dark:bg-surface-dark-raised"
      data-testid="float-card"
    >
      <h2 className="text-title-large text-ink-primary dark:text-ink-dark-primary">{t.title}</h2>

      {receipt === undefined && topUp === undefined ? <p className={`mt-sm ${muted}`}>{t.waiting}</p> : null}

      {topUp ? (
        <div className="mt-md flex flex-col gap-sm" data-testid="float-topup">
          {topUp.status === 'requested' && !topUpLapsed ? (
            <>
              <h3 className="text-title-medium text-ink-primary dark:text-ink-dark-primary">{t.topUpTitle}</h3>
              <p className={body}>
                {fill(t.topUpBody, { spent: money(topUp.spent), amount: money(topUp.amount), float: money(topUp.float) })}
              </p>
              {topUp.receiptPath ? (
                <PrivateImage
                  buckets={RECEIPT_BUCKETS}
                  path={topUp.receiptPath}
                  alt={t.receipt}
                  label={t.receipt}
                  testId="float-topup-photo"
                />
              ) : null}
              <p className={muted}>{fill(t.topUpRespondBy, { time: formatDateTime(topUp.respondBy) })}</p>
              {canAnswer && armed === 'declineTopUp' ? (
                <div className="flex flex-col gap-sm">
                  <p className={body}>{fill(t.topUpDeclineWarning, { amount: money(topUp.amount) })}</p>
                  <div className="flex flex-wrap gap-md">
                    <button
                      type="button"
                      data-testid="float-topup-decline-confirm"
                      disabled={busy}
                      onClick={() =>
                        void act(`topUp:${topUp.id}:decline`, (idempotencyKey) =>
                          itemFloatRepository.respondToTopUp({
                            jobId: job.id,
                            topUpId: topUp.id,
                            approve: false,
                            idempotencyKey,
                          }),
                        )
                      }
                      className={primary}
                    >
                      {t.topUpDeclineConfirm}
                    </button>
                    <button type="button" disabled={busy} onClick={() => setArmed(null)} className={secondary}>
                      {dict.common.cancel}
                    </button>
                  </div>
                </div>
              ) : canAnswer ? (
                <div className="flex flex-wrap gap-md">
                  <button
                    type="button"
                    data-testid="float-topup-approve"
                    disabled={busy}
                    onClick={() =>
                      void act(`topUp:${topUp.id}:approve`, (idempotencyKey) =>
                        itemFloatRepository.respondToTopUp({
                          jobId: job.id,
                          topUpId: topUp.id,
                          approve: true,
                          idempotencyKey,
                        }),
                      )
                    }
                    className={primary}
                  >
                    {fill(t.topUpApprove, { amount: money(topUp.amount) })}
                  </button>
                  <button
                    type="button"
                    data-testid="float-topup-decline"
                    disabled={busy}
                    onClick={() => setArmed('declineTopUp')}
                    className={secondary}
                  >
                    {t.topUpDecline}
                  </button>
                </div>
              ) : null}
            </>
          ) : topUp.status === 'approved' && payTotal ? (
            <>
              <Link
                href={`/${locale}/requests/${job.id}/pay`}
                data-testid="float-topup-pay"
                className={`w-fit ${primary}`}
              >
                {fill(t.topUpPay, { amount: money(payTotal) })}
              </Link>
              <p className={muted}>{t.topUpPayNote}</p>
            </>
          ) : (
            <p className={body} data-testid="float-topup-status">
              {topUp.status === 'paid'
                ? fill(t.topUpPaid, { amount: money(topUp.amount) })
                : topUp.status === 'declined'
                  ? fill(t.topUpDeclined, { amount: money(topUp.amount) })
                  : topUpLapsed
                    ? fill(t.topUpExpired, { amount: money(topUp.amount) })
                    : topUp.status === 'refunded'
                      ? fill(t.topUpRefunded, { amount: money(topUp.amount) })
                      : t.topUpCancelled}
            </p>
          )}
        </div>
      ) : null}

      {receipt && !topUpOpen ? (
        <div className="mt-md flex flex-col gap-sm" data-testid="float-receipt">
          <div className="divide-y divide-outline dark:divide-outline-dark">
            <Row label={t.floatLabel} value={float} testId="float-line-float" />
            {paidExtra ? <Row label={dict.payment.topUp.extraLabel} value={paidExtra} testId="float-line-extra" /> : null}
            <Row label={t.spentLabel} value={receipt.spent} testId="float-line-spent" />
            {unused && unused.amountMinor > 0 ? (
              <Row label={t.unusedLabel} value={unused} testId="float-line-unused" />
            ) : null}
          </div>
          {receipt.receiptPath ? (
            <PrivateImage
              buckets={RECEIPT_BUCKETS}
              path={receipt.receiptPath}
              alt={t.receipt}
              label={t.receipt}
              testId="float-receipt-photo"
            />
          ) : null}
          {receipt.approvedAt ? (
            <p className={body} data-testid="float-receipt-approved">
              {unused && unused.amountMinor > 0
                ? fill(t.approvedRefund, { spent: money(receipt.spent), unused: money(unused) })
                : fill(t.approved, { spent: money(receipt.spent) })}
            </p>
          ) : RECEIPT_APPROVABLE.has(job.status) ? (
            armed === 'approveReceipt' ? (
              <div className="flex flex-col gap-sm">
                <p className={body}>{t.approveBody}</p>
                <div className="flex flex-wrap gap-md">
                  <button
                    type="button"
                    data-testid="float-receipt-approve-confirm"
                    disabled={busy}
                    onClick={() =>
                      void act('approveReceipt', (idempotencyKey) =>
                        itemFloatRepository.approveReceipt(job.id, idempotencyKey),
                      )
                    }
                    className={primary}
                  >
                    {t.approveConfirm}
                  </button>
                  <button type="button" disabled={busy} onClick={() => setArmed(null)} className={secondary}>
                    {dict.common.cancel}
                  </button>
                </div>
              </div>
            ) : (
              <>
                <div>
                  <button
                    type="button"
                    data-testid="float-receipt-approve"
                    onClick={() => setArmed('approveReceipt')}
                    className={primary}
                  >
                    {t.approveCta}
                  </button>
                </div>
                <p className={muted}>
                  {autoApproveHours === undefined ? t.autoApproveSoon : fill(t.autoApprove, { hours: autoApproveHours })}
                </p>
                <p className={muted}>{t.disputeHint}</p>
              </>
            )
          ) : null}
        </div>
      ) : null}

      {error ? (
        <p role="alert" className="mt-sm text-body-small text-error dark:text-error-dark">
          {error}
        </p>
      ) : null}
    </section>
  );
}
