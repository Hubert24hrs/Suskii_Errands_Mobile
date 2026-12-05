// Row → view mapping for the finance console. Pure and import-free at runtime (type
// imports only), so `node --test` can load it without the Next.js toolchain.
//
// bigint columns arrive from PostgREST as JSON numbers, `numeric` as strings; both are
// parsed as integers. Money is never added across rows here: each row is one currency.

import type { FinanceSummaryRow, PaymentException } from '@/mocks/repos/finance';
import type { Money } from '@/mocks/types';

type Row = Record<string, unknown>;

/** An integer from a number or an integer string; anything else is a mapping error. */
export function asInteger(value: unknown): number {
  if (value === null || value === undefined) return 0;
  if (typeof value === 'number' && Number.isFinite(value)) return Math.trunc(value);
  if (typeof value === 'string' && /^-?\d+$/.test(value.trim())) {
    const n = Number.parseInt(value, 10);
    if (Number.isSafeInteger(n)) return n;
  }
  throw new Error(`not an integer: ${String(value)}`);
}

function money(amountMinor: unknown, currency: string): Money {
  return { amountMinor: asInteger(amountMinor), currency };
}

function trimmed(value: unknown): string {
  return value === null || value === undefined ? '' : String(value).trim();
}

/** One admin_finance_summary row. `char(n)` values may arrive space-padded. */
export function mapFinanceSummaryRow(row: Row): FinanceSummaryRow {
  const currency = trimmed(row['currency']).toUpperCase();
  return {
    country: trimmed(row['country_code']).toUpperCase(),
    currency,
    paymentsCount: asInteger(row['payments_count']),
    collected: money(row['collected_minor'], currency),
    gatewayFees: money(row['gateway_fees_minor'], currency),
    commission: money(row['commission_minor'], currency),
    providerShare: money(row['provider_share_minor'], currency),
    refunded: money(row['refunded_minor'], currency),
    payoutsSucceededCount: asInteger(row['payouts_succeeded_count']),
    payoutsSucceeded: money(row['payouts_succeeded_minor'], currency),
    payoutsFailedCount: asInteger(row['payouts_failed_count']),
    payoutsInFlight: money(row['payouts_in_flight_minor'], currency),
    heldNow: money(row['held_now_minor'], currency),
    openExceptions: asInteger(row['open_exceptions']),
  };
}

function optionalDate(value: unknown): Date | undefined {
  return value === null || value === undefined ? undefined : new Date(String(value));
}

function optionalString(value: unknown): string | undefined {
  return value === null || value === undefined ? undefined : String(value);
}

/** One payment_exceptions row. Amount is absent when the gateway did not say. */
export function mapPaymentException(row: Row): PaymentException {
  const currency = trimmed(row['currency']).toUpperCase();
  const amount =
    row['amount_minor'] === null || row['amount_minor'] === undefined || currency === ''
      ? undefined
      : money(row['amount_minor'], currency);
  const detail = row['detail'];
  return {
    id: String(row['id']),
    paymentId: optionalString(row['payment_id']),
    gateway: String(row['gateway'] ?? ''),
    reference: String(row['reference'] ?? ''),
    kind: String(row['kind'] ?? ''),
    amount,
    detail:
      detail !== null && typeof detail === 'object' && !Array.isArray(detail)
        ? (detail as Record<string, unknown>)
        : {},
    createdAt: new Date(String(row['created_at'])),
    resolvedAt: optionalDate(row['resolved_at']),
    resolvedBy: optionalString(row['resolved_by']),
    resolution: optionalString(row['resolution']),
  };
}

/** Unresolved first, then newest first within each group. Returns a new array. */
export function sortPaymentExceptions(rows: readonly PaymentException[]): PaymentException[] {
  return [...rows].sort((a, b) => {
    const open = Number(a.resolvedAt !== undefined) - Number(b.resolvedAt !== undefined);
    if (open !== 0) return open;
    return b.createdAt.getTime() - a.createdAt.getTime();
  });
}
