// Finance: what in-app payments collected, cost and paid out per country and currency
// (admin_finance_summary), and the captures the webhook could not apply on its own
// (payment_exceptions + resolve_payment_exception). Super admin and finance only, the
// same people as the payments console.
//
// Money is one row per country AND currency, so nothing here ever adds NGN to RWF.

import {
  heldPayoutId,
  problemBar,
  type PaymentProblemKind,
  type ProblemPlace,
} from '../../lib/paymentProblems';
import { AppError } from '../errors';
import type { AdminUser, Money } from '../types';
import { MockRepo } from './base';

export type PaymentExceptionKind = PaymentProblemKind;

/**
 * One (country, currency) cell of admin_finance_summary. Amounts in minor units, each one the
 * server's own figure: nothing here is added up or subtracted in the console.
 *
 * The platform's revenue comes in two halves that each side of a job sees only its own of
 * (ADR-0040): the customer's service charge, on top of the price, and the provider's commission,
 * off their earnings. It bears every gateway and payout fee itself.
 */
export interface FinanceSummaryRow {
  country: string;
  currency: string;
  paymentsCount: number;
  /** Everything customers paid: the price less any promo, the service charge and goods money. */
  collected: Money;
  /** The service charge inside `collected`. */
  serviceCharge: Money;
  /** What the gateway charged to collect the payments. Suskii absorbs it, not the provider. */
  gatewayFees: Money;
  /** Commission on the jobs paid in the window, as each job's terms set it. */
  commission: Money;
  /** What the providers earn on the jobs paid in the window. */
  providerShare: Money;
  refunded: Money;
  /** Commission the ledger recognised as revenue in the window, after refunds and disputes. */
  commissionRevenue: Money;
  /** Service charge the ledger recognised as revenue in the window. */
  serviceChargeRevenue: Money;
  /** The platform's cost of moving money: the gateway fees it bore plus payout transfer fees. */
  processingFees: Money;
  /** Commission revenue plus service charge revenue, less processing fees. */
  netRevenue: Money;
  payoutsSucceededCount: number;
  payoutsSucceeded: Money;
  payoutsFailedCount: number;
  payoutsInFlight: Money;
  /** Held right now, whatever the window, service charge included. */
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
  /** Missing on a resolved one, and when it could not be read. */
  place?: ProblemPlace;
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

// Demo data under the owner's terms of 2026-12-07: customers pay the price plus the service
// charge, providers earn the price less commission, and the platform pays every fee. Processing
// fees are the collections' gateway fees plus payout transfer fees, and net revenue is the two
// revenue streams less them, as admin_finance_summary returns it.
const SUMMARY: FinanceSummaryRow[] = [
  {
    country: 'NG',
    currency: 'NGN',
    paymentsCount: 42,
    collected: m(126_000_000, 'NGN'),
    serviceCharge: m(6_000_000, 'NGN'),
    gatewayFees: m(1_764_000, 'NGN'),
    commission: m(12_000_000, 'NGN'),
    providerShare: m(108_000_000, 'NGN'),
    refunded: m(4_200_000, 'NGN'),
    commissionRevenue: m(9_800_000, 'NGN'),
    serviceChargeRevenue: m(4_900_000, 'NGN'),
    processingFees: m(1_930_625, 'NGN'),
    netRevenue: m(12_769_375, 'NGN'),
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
    collected: m(184_800, 'RWF'),
    serviceCharge: m(8_800, 'RWF'),
    gatewayFees: m(5_544, 'RWF'),
    commission: m(17_600, 'RWF'),
    providerShare: m(158_400, 'RWF'),
    refunded: m(0, 'RWF'),
    commissionRevenue: m(12_000, 'RWF'),
    serviceChargeRevenue: m(6_000, 'RWF'),
    processingFees: m(7_044, 'RWF'),
    netRevenue: m(10_956, 'RWF'),
    payoutsSucceededCount: 5,
    payoutsSucceeded: m(97_200, 'RWF'),
    payoutsFailedCount: 0,
    payoutsInFlight: m(10_800, 'RWF'),
    heldNow: m(46_800, 'RWF'),
    openExceptions: 1,
  },
];

function seedExceptions(): PaymentException[] {
  const hoursAgo = (h: number) => new Date(Date.now() - h * 3_600_000);
  return [
    {
      id: '7',
      gateway: 'flutterwave',
      reference: 'suskii-payout-demo-1',
      kind: 'payout_held',
      amount: m(495_000, 'NGN'),
      place: { kind: 'yours', country: 'NG' },
      detail: { payout_id: 'payout-demo-1', reason: 'gateway_insufficient_balance' },
      createdAt: hoursAgo(1),
    },
    {
      id: '6',
      paymentId: 'pay-ng-0201',
      gateway: 'flutterwave',
      reference: 'SKE-PAY-5C81D0',
      kind: 'chargeback_needs_review',
      amount: m(860_000, 'NGN'),
      place: { kind: 'yours', country: 'NG' },
      detail: {
        request_id: 'job-9',
        payment_kind: 'job',
        reason_key: 'ERR_CHARGEBACK_NEEDS_REVIEW',
        why: 'the job carries goods money',
        chargeback_reason: 'customer_disputed',
      },
      createdAt: hoursAgo(4),
    },
    {
      id: '5',
      paymentId: 'pay-ng-0198',
      gateway: 'flutterwave',
      reference: 'refund:rf-demo-2',
      kind: 'refund_failed',
      amount: m(275_000, 'NGN'),
      place: { kind: 'yours', country: 'NG' },
      detail: {
        refund_id: 'rf-demo-2',
        reason: 'gateway_not_enabled',
        charge_id: '900102',
        charge_reference: 'SKE-PAY-31E7A9',
      },
      createdAt: hoursAgo(8),
    },
    {
      id: '4',
      paymentId: 'pay-ng-0196',
      gateway: 'flutterwave',
      reference: 'SKE-PAY-88F2C3',
      kind: 'late_capture',
      amount: m(577_500, 'NGN'),
      place: { kind: 'yours', country: 'NG' },
      detail: { status: 'held', charge_id: '900099', recorded_charge_id: '900098' },
      createdAt: hoursAgo(12),
    },
    {
      id: '3',
      paymentId: 'pay-ng-0193',
      gateway: 'flutterwave',
      reference: 'SKE-PAY-7F3A21',
      kind: 'late_capture',
      amount: m(1_250_000, 'NGN'),
      place: { kind: 'yours', country: 'NG' },
      detail: { status: 'refunded' },
      createdAt: hoursAgo(26),
    },
    {
      id: '2',
      paymentId: 'pay-rw-0011',
      gateway: 'flutterwave',
      reference: 'SKE-PAY-19BC04',
      kind: 'amount_mismatch',
      amount: m(9_000, 'RWF'),
      place: { kind: 'yours', country: 'RW' },
      detail: { expected: 12_000 },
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
    const admin = this.requirePermission('payments.read');
    return this.exceptions.map((e) => ({
      ...e,
      place: e.resolvedAt ? undefined : this.placeFor(admin, e),
    }));
  }

  /** As row security shows it: what is outside this person's countries is not theirs. */
  private placeFor(admin: AdminUser, { place }: PaymentException): ProblemPlace {
    if (place?.kind !== 'yours') return { kind: 'nowhere' };
    return this.inScope(admin, place.country ?? '') ? place : { kind: 'elsewhere' };
  }

  /** The server gives one answer for a problem that is gone and one outside the caller's countries. */
  private barred(admin: AdminUser, row: PaymentException): boolean {
    return problemBar(this.placeFor(admin, row), admin.countryScope ?? null) !== undefined;
  }

  async resolvePaymentException(exceptionId: string, resolution: string): Promise<boolean> {
    await this.gate();
    const admin = this.requirePermission('payments.approve');
    const note = resolution.trim();
    if (note.length < RESOLUTION_MIN || note.length > RESOLUTION_MAX) {
      throw new AppError('ERR_INVALID_ARGUMENT');
    }
    const row = this.exceptions.find((e) => e.id === exceptionId && !e.resolvedAt);
    if (!row || this.barred(admin, row)) throw new AppError('ERR_PAYMENT_NOT_FOUND');
    row.resolvedAt = this.now();
    row.resolvedBy = admin.name;
    row.resolution = note;
    this.audit('payment_exception.resolved', `payment_exception/${exceptionId}`, note);
    return true;
  }

  async releasePayout(payoutId: string, note: string, idempotencyKey: string): Promise<void> {
    await this.gate();
    const admin = this.requireSensitive('payments.approve');
    await this.idempotent('finance.releasePayout', idempotencyKey, payoutId, () => {
      if (note.length < RESOLUTION_MIN || note.length > RESOLUTION_MAX) {
        throw new AppError('ERR_INVALID_ARGUMENT');
      }
      const row = this.exceptions.find((e) => heldPayoutId(e.kind, e.detail) === payoutId);
      if (!row || this.barred(admin, row)) throw new AppError('ERR_PAYOUT_NOT_FOUND');
      if (row.resolvedAt) throw new AppError('ERR_ILLEGAL_TRANSITION');
      row.resolvedAt = this.now();
      row.resolvedBy = admin.name;
      row.resolution = note;
      this.audit('payout.released', `payouts/${payoutId}`, note);
    });
  }
}
