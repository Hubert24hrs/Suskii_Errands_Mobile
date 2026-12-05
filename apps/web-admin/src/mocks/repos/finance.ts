// Finance: what in-app payments collected, cost and paid out per country and currency
// (admin_finance_summary), and the captures the webhook could not apply on its own
// (payment_exceptions + resolve_payment_exception). Super admin and finance only, the
// same people as the payments console.
//
// Money is one row per country AND currency, so nothing here ever adds NGN to RWF.

import { AppError } from '../errors';
import type { Money } from '../types';
import { MockRepo } from './base';

export type PaymentExceptionKind =
  | 'late_capture'
  | 'amount_mismatch'
  | 'currency_mismatch'
  | 'unknown_reference';

/** One (country, currency) cell of admin_finance_summary. Amounts in minor units. */
export interface FinanceSummaryRow {
  country: string;
  currency: string;
  paymentsCount: number;
  collected: Money;
  /** What the gateway charged. Suskii absorbs it: a platform cost, not the provider's. */
  gatewayFees: Money;
  commission: Money;
  providerShare: Money;
  refunded: Money;
  payoutsSucceededCount: number;
  payoutsSucceeded: Money;
  payoutsFailedCount: number;
  payoutsInFlight: Money;
  heldNow: Money;
  openExceptions: number;
}

export interface PaymentException {
  /** bigint on the server; kept as a string. */
  id: string;
  paymentId?: string;
  gateway: string;
  reference: string;
  /** A kind this console does not know yet arrives as-is rather than being dropped. */
  kind: PaymentExceptionKind | (string & {});
  amount?: Money;
  detail: Record<string, unknown>;
  createdAt: Date;
  resolvedAt?: Date;
  resolvedBy?: string;
  resolution?: string;
}

export interface FinanceFilter {
  /** Inclusive dates, YYYY-MM-DD. */
  from: string;
  to: string;
  /** ISO 3166-1 alpha-2; omitted = every country the caller may see. */
  country?: string;
}

/** The server's own bounds, checked here too so a typo is caught before the call. */
export const FINANCE_MAX_WINDOW_DAYS = 366;
export const RESOLUTION_MIN = 3;
export const RESOLUTION_MAX = 500;

function days(from: string, to: string): number {
  return Math.round((Date.parse(`${to}T00:00:00Z`) - Date.parse(`${from}T00:00:00Z`)) / 86_400_000);
}

/** ERR_INVALID_ARGUMENT for an unparseable, inverted or over-long window. */
export function validateFinanceWindow(filter: FinanceFilter): void {
  const span = days(filter.from, filter.to);
  if (!Number.isFinite(span) || span < 0 || span > FINANCE_MAX_WINDOW_DAYS) {
    throw new AppError('ERR_INVALID_ARGUMENT');
  }
}

const m = (amountMinor: number, currency: string): Money => ({ amountMinor, currency });

// Demo data: 10% commission, provider 90% of the job price; Suskii pays the gateway fee.
const SUMMARY: FinanceSummaryRow[] = [
  {
    country: 'NG',
    currency: 'NGN',
    paymentsCount: 42,
    collected: m(126_500_000, 'NGN'),
    gatewayFees: m(1_771_000, 'NGN'),
    commission: m(12_650_000, 'NGN'),
    providerShare: m(113_850_000, 'NGN'),
    refunded: m(4_200_000, 'NGN'),
    payoutsSucceededCount: 31,
    payoutsSucceeded: m(88_120_000, 'NGN'),
    payoutsFailedCount: 2,
    payoutsInFlight: m(6_300_000, 'NGN'),
    heldNow: m(19_430_000, 'NGN'),
    openExceptions: 2,
  },
  {
    country: 'RW',
    currency: 'RWF',
    paymentsCount: 9,
    collected: m(184_000, 'RWF'),
    gatewayFees: m(5_520, 'RWF'),
    commission: m(18_400, 'RWF'),
    providerShare: m(165_600, 'RWF'),
    refunded: m(0, 'RWF'),
    payoutsSucceededCount: 5,
    payoutsSucceeded: m(97_200, 'RWF'),
    payoutsFailedCount: 0,
    payoutsInFlight: m(21_600, 'RWF'),
    heldNow: m(46_800, 'RWF'),
    openExceptions: 1,
  },
];

function seedExceptions(): PaymentException[] {
  const hoursAgo = (h: number) => new Date(Date.now() - h * 3_600_000);
  return [
    {
      id: '3',
      paymentId: 'pay-ng-0193',
      gateway: 'flutterwave',
      reference: 'SKE-PAY-7F3A21',
      kind: 'late_capture',
      amount: m(1_250_000, 'NGN'),
      detail: { expired_at: hoursAgo(30).toISOString() },
      createdAt: hoursAgo(26),
    },
    {
      id: '2',
      paymentId: 'pay-rw-0011',
      gateway: 'flutterwave',
      reference: 'SKE-PAY-19BC04',
      kind: 'amount_mismatch',
      amount: m(9_000, 'RWF'),
      detail: { expected_minor: 12_000 },
      createdAt: hoursAgo(50),
    },
    {
      id: '1',
      gateway: 'flutterwave',
      reference: 'FLW-UNKNOWN-55821',
      kind: 'unknown_reference',
      amount: m(500_000, 'NGN'),
      detail: {},
      createdAt: hoursAgo(120),
      resolvedAt: hoursAgo(100),
      resolvedBy: 'Finance (demo)',
      resolution: 'Test charge from the gateway dashboard; no customer involved.',
    },
  ];
}

export class MockFinanceRepository extends MockRepo {
  private readonly exceptions = seedExceptions();

  async financeSummary(filter: FinanceFilter): Promise<FinanceSummaryRow[]> {
    await this.gate();
    this.requirePermission('payments.read');
    validateFinanceWindow(filter);
    return SUMMARY.filter((r) => !filter.country || r.country === filter.country).map((r) => ({
      ...r,
      openExceptions: this.exceptions.filter(
        (e) => !e.resolvedAt && (!e.amount || e.amount.currency === r.currency),
      ).length,
    }));
  }

  async listPaymentExceptions(): Promise<PaymentException[]> {
    await this.gate();
    this.requirePermission('payments.read');
    return this.exceptions.map((e) => ({ ...e }));
  }

  async resolvePaymentException(exceptionId: string, resolution: string): Promise<boolean> {
    await this.gate();
    const admin = this.requirePermission('payments.approve');
    const note = resolution.trim();
    if (note.length < RESOLUTION_MIN || note.length > RESOLUTION_MAX) {
      throw new AppError('ERR_INVALID_ARGUMENT');
    }
    const row = this.exceptions.find((e) => e.id === exceptionId && !e.resolvedAt);
    if (!row) throw new AppError('ERR_PAYMENT_NOT_FOUND');
    row.resolvedAt = this.now();
    row.resolvedBy = admin.name;
    row.resolution = note;
    this.audit('payment_exception.resolved', `payment_exception/${exceptionId}`, note);
    return true;
  }
}
