'use client';

// What a dispute screen shows of one dispute, shared by the list, the dispute page and the
// request page's dispute card. Mirrors apps/mobile/lib/features/shared/dispute_widgets.dart.

import type { Dictionary } from '@/lib/i18n/en';
import { isAppError } from '@/lib/repositories';
import { formatMoney } from '@/components/MoneyText';
import type { Dispute, DisputeStatus } from '@/mocks/types';

export type ChipTone = 'neutral' | 'info' | 'success' | 'warning' | 'error';

/** Maps any error to localized copy; unknown codes fall back to ERR_INTERNAL. */
export function errorText(dict: Dictionary, error: unknown): string {
  if (isAppError(error)) {
    const table = dict.errors as Record<string, string>;
    return table[error.code] ?? dict.errors.ERR_INTERNAL;
  }
  return dict.errors.ERR_INTERNAL;
}

/** A reason this build has no words for reads as "Something else", never as its code. */
export function reasonLabel(dict: Dictionary, reasonKey: string): string {
  const table = dict.disputes.sheet.reasons as Record<string, string>;
  return table[reasonKey] ?? dict.disputes.sheet.reasons.other;
}

/** Who opened the dispute, as its reader would say it; null when the server did not say. */
export function openedByLabel(dict: Dictionary, dispute: Dispute): string | null {
  if (dispute.openedByStaff) return dict.disputes.openedByStaff;
  if (dispute.openedByMe === undefined) return null;
  return dispute.openedByMe ? dict.disputes.openedByYou : dict.disputes.openedByOther;
}

export function statusLabel(dict: Dictionary, status: DisputeStatus): string {
  const table = dict.disputes.statuses as Record<string, string>;
  return table[status] ?? status;
}

export function statusTone(status: DisputeStatus): ChipTone {
  switch (status) {
    case 'open':
      return 'warning';
    case 'in_review':
      return 'info';
    case 'resolved':
      return 'success';
    case 'rejected':
      return 'error';
    case 'withdrawn':
      return 'neutral';
  }
}

/** Dates in en-NG, the same format on every screen. */
export function formatDateTime(date: Date): string {
  return new Intl.DateTimeFormat('en-NG', { dateStyle: 'medium', timeStyle: 'short' }).format(
    date,
  );
}

export function formatDate(date: Date): string {
  return new Intl.DateTimeFormat('en-NG', { dateStyle: 'medium' }).format(date);
}

export function fill(template: string, values: Record<string, string | number>): string {
  return template.replace(/\{(\w+)\}/g, (match, name: string) =>
    name in values ? String(values[name]) : match,
  );
}

export function isActive(dispute: Dispute): boolean {
  return dispute.status === 'open' || dispute.status === 'in_review';
}

export function outcomeLabel(dict: Dictionary, resolutionKey: string): string {
  const table = dict.disputes.outcomes as Record<string, string>;
  return table[resolutionKey] ?? dict.disputes.outcomes.other;
}

export function stockReason(dict: Dictionary, resolutionKey: string): string {
  const table = dict.disputes.stockReasons as Record<string, string>;
  return table[resolutionKey] ?? dict.disputes.stockReasons.other;
}

/**
 * The one money line a list row shows: what came back to the customer, or what the provider
 * received. Undefined while undecided, and when the server could not state the amount: no line
 * is better than a wrong one, so this never falls back to the refund on the job price.
 */
export function moneyLine(dict: Dictionary, dispute: Dispute): string | undefined {
  const outcome = dispute.outcome;
  if (!outcome) return undefined;
  if (dispute.myRole === 'provider') {
    const received = outcome.providerReceived;
    if (!received) return undefined;
    // A full refund where this side bears the payment fee; the page says what the fee is.
    if (received.amountMinor < 0) {
      return `${dict.disputes.youReceived}: ${formatMoney(0, received.currency)}`;
    }
    return received.amountMinor === 0
      ? dict.disputes.youReceivedNothing
      : `${dict.disputes.youReceived}: ${formatMoney(received.amountMinor, received.currency)}`;
  }
  const returned = outcome.customerReturned;
  if (!returned) return undefined;
  return returned.amountMinor === 0
    ? dict.disputes.nothingReturned
    : `${dict.disputes.returnedToYou}: ${formatMoney(returned.amountMinor, returned.currency)}`;
}

function Row({ label, value, testId }: { label: string; value: string; testId?: string }) {
  return (
    <div className="flex flex-wrap items-baseline justify-between gap-md" data-testid={testId}>
      <span className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
        {label}
      </span>
      <span className="text-title-medium text-ink-primary dark:text-ink-dark-primary">{value}</span>
    </div>
  );
}

/** The decision in plain words, the officer's reason or a stock sentence, and this side's
 * amounts only. */
export function OutcomeCard({ dispute, dict }: { dispute: Dispute; dict: Dictionary }) {
  const outcome = dispute.outcome;
  if (!outcome) return null;
  const d = dict.disputes;
  const faults = d.faults as Record<string, string>;
  const charge = outcome.serviceChargeReturned;
  return (
    <section
      data-testid="dispute-outcome"
      className="rounded-lg border border-outline bg-surface-raised p-xl dark:border-outline-dark dark:bg-surface-dark-raised"
    >
      <h2 className="text-title-medium text-ink-secondary dark:text-ink-dark-secondary">
        {d.outcomeTitle}
      </h2>
      <p className="mt-xs text-title-large text-ink-primary dark:text-ink-dark-primary">
        {outcomeLabel(dict, outcome.resolutionKey)}
      </p>
      {outcome.resolvedAt ? (
        <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
          {formatDateTime(outcome.resolvedAt)}
        </p>
      ) : null}
      <p className="mt-md text-body-medium text-ink-primary dark:text-ink-dark-primary">
        {outcome.partyReason ?? stockReason(dict, outcome.resolutionKey)}
      </p>
      {outcome.fault ? (
        <div className="mt-md">
          <Row label={d.faultLabel} value={faults[outcome.fault] ?? outcome.fault} />
        </div>
      ) : null}
      <div className="mt-md flex flex-col gap-xs">
        {dispute.myRole === 'provider' ? (
          outcome.providerReceived ? (
            outcome.providerReceived.amountMinor === 0 ? (
              <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
                {d.youReceivedNothing}
              </p>
            ) : outcome.providerReceived.amountMinor < 0 ? (
              // A full refund where this side bears the payment fee: nothing came in, and the fee
              // still comes out of earnings.
              <>
                <Row
                  testId="dispute-outcome-amount"
                  label={d.youReceived}
                  value={formatMoney(0, outcome.providerReceived.currency)}
                />
                <p
                  data-testid="dispute-outcome-fee"
                  className="text-body-small text-ink-secondary dark:text-ink-dark-secondary"
                >
                  {fill(d.paymentFeeFromEarnings, {
                    amount: formatMoney(
                      -outcome.providerReceived.amountMinor,
                      outcome.providerReceived.currency,
                    ),
                  })}
                </p>
              </>
            ) : (
              <Row
                testId="dispute-outcome-amount"
                label={d.youReceived}
                value={formatMoney(
                  outcome.providerReceived.amountMinor,
                  outcome.providerReceived.currency,
                )}
              />
            )
          ) : null
        ) : outcome.customerReturned ? (
          outcome.customerReturned.amountMinor === 0 ? (
            <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
              {d.nothingReturned}
            </p>
          ) : (
            <>
              <Row
                testId="dispute-outcome-amount"
                label={d.returnedToYou}
                value={formatMoney(
                  outcome.customerReturned.amountMinor,
                  outcome.customerReturned.currency,
                )}
              />
              {charge ? (
                <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
                  {charge.amountMinor > 0
                    ? fill(d.serviceChargeIncluded, {
                        amount: formatMoney(charge.amountMinor, charge.currency),
                      })
                    : d.serviceChargeKept}
                </p>
              ) : null}
            </>
          )
        ) : null}
        {dispute.myRole === 'provider' &&
        outcome.refundOnJob &&
        outcome.refundOnJob.amountMinor > 0 ? (
          <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
            {d.refundedToCustomer}:{' '}
            {formatMoney(outcome.refundOnJob.amountMinor, outcome.refundOnJob.currency)}
          </p>
        ) : null}
      </div>
    </section>
  );
}
