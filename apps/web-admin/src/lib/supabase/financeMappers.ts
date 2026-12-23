// Row → view mapping for the money the console shows: the finance summary and payment
// exceptions, the amounts recorded on a payment, payout or withdrawal, the dispute resolution
// quote, and the two lists behind the money alarm (stuck payouts, stalled paid jobs). Pure and import-free at runtime (type imports only), so `node --test` can
// load it without the Next.js toolchain.
//
// bigint columns arrive from PostgREST as JSON numbers, `numeric` as strings; both are
// parsed as integers. Money is never added across rows here: each row is one currency. Nor is
// a figure derived from others: every amount below is the server's own.

import type { FinanceSummaryRow, PaymentException } from '@/mocks/repos/finance';
import type {
  DisputePartyHistory,
  DisputePartyRecord,
  DisputeResolutionAction,
  DisputeResolutionQuote,
  DisputeResolutionRecord,
  Money,
  JobStatus,
  ManualPayout,
  ManualPayoutTotals,
  PaymentAmounts,
  PayoutAccountNumber,
  PayoutNameCheck,
  PayoutRail,
  StalledJob,
  StuckPayout,
  UncheckedPayoutAccount,
} from '@/mocks/types';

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

/** A person's name. An account starts without one, and the server then sends an empty text. */
function personNamed(value: unknown): string | undefined {
  return trimmed(value) || undefined;
}

/** `char(3)` may arrive space-padded. */
function currencyOf(row: Row): string {
  return trimmed(row['currency']).toUpperCase();
}

/**
 * A column the server must have sent. Absent means a backend older than ADR-0040, and a zero
 * shown in its place would read as a fact about money, so it is an error instead.
 */
function required(row: Row, column: string, currency: string, source: string): Money {
  if (row[column] === undefined) throw new Error(`${source} returned no ${column}`);
  return money(row[column], currency);
}

/** One admin_finance_summary row. `char(n)` values may arrive space-padded. */
export function mapFinanceSummaryRow(row: Row): FinanceSummaryRow {
  const currency = currencyOf(row);
  const summary = 'admin_finance_summary';
  return {
    country: trimmed(row['country_code']).toUpperCase(),
    currency,
    paymentsCount: asInteger(row['payments_count']),
    collected: money(row['collected_minor'], currency),
    serviceCharge: required(row, 'service_charge_minor', currency, summary),
    gatewayFees: money(row['gateway_fees_minor'], currency),
    commission: money(row['commission_minor'], currency),
    providerShare: money(row['provider_share_minor'], currency),
    refunded: money(row['refunded_minor'], currency),
    commissionRevenue: required(row, 'commission_revenue_minor', currency, summary),
    serviceChargeRevenue: required(row, 'service_charge_revenue_minor', currency, summary),
    processingFees: required(row, 'processing_fees_minor', currency, summary),
    // The books' answer, not recomputed from the lines above it.
    netRevenue: required(row, 'net_revenue_minor', currency, summary),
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
/** A `staff_stuck_payouts` row. */
export function mapStuckPayout(row: Row): StuckPayout {
  return {
    payoutId: String(row['payout_id']),
    status: String(row['status'] ?? ''),
    amount: money(row['amount_minor'], currencyOf(row)),
    country: trimmed(row['country_code']).toUpperCase(),
    gateway: String(row['gateway'] ?? ''),
    transferId: optionalString(row['gateway_transfer_id']),
    reference: optionalString(row['gateway_reference']),
    stuckSince: new Date(String(row['stuck_since'])),
    hoursStuck: asInteger(row['hours_stuck']),
    lastCheckedAt: optionalDate(row['last_checked_at']),
  };
}

export function mapStalledJob(row: Row): StalledJob {
  return {
    requestId: String(row['request_id']),
    status: String(row['status'] ?? '') as JobStatus,
    country: trimmed(row['country_code']).toUpperCase(),
    stalledSince: new Date(String(row['stalled_since'])),
    hoursStalled: asInteger(row['hours_stalled']),
    lastCheckedAt: optionalDate(row['last_checked_at']),
  };
}

export function mapPaymentException(row: Row): PaymentException {
  const currency = currencyOf(row);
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

// ---------------------------------------------------------------------------
// Payments, payouts and withdrawals
// ---------------------------------------------------------------------------

/**
 * A customer payment as recorded (`payments`). `amount_minor` is everything the customer paid:
 * the job's part (the price less any promo), the service charge, and any goods money with its
 * fee. `fee_minor` is what the gateway took, which the platform bears under the current terms;
 * it is NULL until the gateway confirms the capture and says what it took.
 */
export function mapCustomerPaymentAmounts(row: Row): PaymentAmounts {
  const currency = currencyOf(row);
  const bps = row['service_charge_bps'];
  const fee = row['fee_minor'];
  return {
    total: money(row['amount_minor'], currency),
    purpose: trimmed(row['kind']) || 'job',
    job: money(row['job_amount_minor'], currency),
    promoDiscount: money(row['discount_minor'], currency),
    serviceCharge: money(row['service_charge_minor'], currency),
    serviceChargeBps: bps === null || bps === undefined ? undefined : asInteger(bps),
    goodsMoney: money(row['float_minor'], currency),
    goodsMoneyFee: money(row['float_surcharge_minor'], currency),
    processingFee: fee === null || fee === undefined ? undefined : money(fee, currency),
  };
}

/**
 * A payout as recorded (`payouts`). The provider is sent `amount_minor` whole: the transfer fee
 * is the platform's (ADR-0034), recorded when the transfer lands, so until then it reads 0 and
 * means "not known yet" rather than "free".
 */
export function mapPayoutAmounts(row: Row): PaymentAmounts {
  const currency = currencyOf(row);
  const fee = asInteger(row['fee_minor']);
  return {
    total: money(row['amount_minor'], currency),
    processingFee:
      fee > 0 || trimmed(row['status']) === 'succeeded' ? money(fee, currency) : undefined,
  };
}

/** A withdrawal as recorded (`withdrawals`): what was asked for. It carries no fee of its own. */
export function mapWithdrawalAmounts(row: Row): PaymentAmounts {
  return { total: money(row['amount_minor'], currencyOf(row)) };
}

// ---------------------------------------------------------------------------
// Disputes
// ---------------------------------------------------------------------------

function quoted(row: Row, column: string, currency: string): Money {
  return required(row, column, currency, 'dispute_resolution_quote');
}

/**
 * One dispute_resolution_quote row. Two refund figures come back and must never be swapped:
 * `refund_minor` is the decision in the job's terms, which is what resolve_dispute takes, and
 * `customer_refund_minor` is what the customer is paid back, the service charge's share
 * included. A missing column is an error rather than a zero, because a wrong figure here
 * would be shown as what somebody is owed.
 */
export function mapDisputeResolutionQuote(
  row: Row,
  action: DisputeResolutionAction,
): DisputeResolutionQuote {
  const currency = currencyOf(row);
  return {
    action,
    heldForJob: quoted(row, 'held_minor', currency),
    jobRefund: quoted(row, 'refund_minor', currency),
    serviceChargeRefund: quoted(row, 'service_charge_refund_minor', currency),
    customerRefund: quoted(row, 'customer_refund_minor', currency),
    releaseToProvider: quoted(row, 'provider_minor', currency),
    commission: quoted(row, 'commission_minor', currency),
    serviceChargeKept: quoted(row, 'service_charge_kept_minor', currency),
    promoFunded: quoted(row, 'promo_minor', currency),
    providerGatewayFee: quoted(row, 'gateway_fee_minor', currency),
  };
}

/**
 * The refund a dispute's resolution created, from the request's `refunds` rows: the one whose
 * reason is the resolution key, newest first, preferring one that has not failed. Its amount
 * is what the customer is paid back, service charge share included (ADR-0040), unlike
 * `disputes.refund_minor`, which is the decision in the job's terms.
 */
export function pickResolutionRefund(
  rows: readonly Row[],
  requestId: string,
  resolutionKey: string,
): DisputeResolutionRecord['customerRefund'] {
  const mine = rows
    .filter(
      (r) => String(r['request_id']) === requestId && trimmed(r['reason_code']) === resolutionKey,
    )
    .sort((a, b) => Date.parse(String(b['created_at'])) - Date.parse(String(a['created_at'])));
  const row = mine.find((r) => trimmed(r['status']) !== 'failed') ?? mine[0];
  if (!row) return undefined;
  const status = trimmed(row['status']);
  return {
    amount: money(row['amount_minor'], currencyOf(row)),
    status: status === 'succeeded' || status === 'failed' ? status : 'pending',
  };
}

function objectOf(value: unknown): Row {
  return value !== null && typeof value === 'object' && !Array.isArray(value) ? (value as Row) : {};
}

/** One side of `dispute_party_history`, counted over that person's OTHER disputes. A count the
 * backend does not send yet stays undefined rather than reading as zero. */
export function mapPartyRecord(value: unknown): DisputePartyRecord {
  const row = objectOf(value);
  const outcomes: Record<string, number> = {};
  for (const [key, count] of Object.entries(objectOf(row['outcomes']))) {
    outcomes[key] = asInteger(count);
  }
  return {
    jobsCompleted: asInteger(row['jobs_completed']),
    disputesOpened: asInteger(row['disputes_opened']),
    disputesAgainst: asInteger(row['disputes_against']),
    disputesOpenedByStaff:
      row['disputes_opened_by_staff'] == null ? undefined : asInteger(row['disputes_opened_by_staff']),
    faultsFound: asInteger(row['faults_found']),
    refundsTotal: money(row['refunds_minor_total'] ?? 0, currencyOf(row)),
    outcomes,
  };
}

export function mapPartyHistory(value: unknown): DisputePartyHistory {
  const row = objectOf(value);
  return { customer: mapPartyRecord(row['customer']), provider: mapPartyRecord(row['provider']) };
}

function railOf(value: unknown): PayoutRail {
  return value === 'mobile_money' ? 'mobile_money' : 'bank';
}

/** Anything the page does not know reads as "nobody checked it", the answer that asks for care. */
function nameCheckOf(value: unknown): PayoutNameCheck {
  return value === 'matched' || value === 'staff' || value === 'failed' ? value : 'not_available';
}

const BLOCKED_REASONS = ['chargeback_review', 'balance_short', 'own_payout'] as const;

/**
 * A `staff_manual_payouts` row. A reason this page has no words for still holds the payout back:
 * read as the strictest one, never as "free to pay".
 */
export function mapManualPayout(row: Row): ManualPayout {
  const currency = currencyOf(row);
  const blocked = optionalString(row['blocked_reason']);
  return {
    payoutId: String(row['payout_id']),
    createdAt: new Date(String(row['created_at'])),
    kind: row['kind'] === 'withdrawal' ? 'withdrawal' : 'job',
    requestId: optionalString(row['request_id']),
    amount: money(row['amount_minor'], currency),
    country: trimmed(row['country_code']).toUpperCase(),
    providerName: personNamed(row['provider_name']) ?? '—',
    holderName: String(row['holder_name'] ?? ''),
    rail: railOf(row['rail']),
    institutionName: String(row['institution_name'] ?? ''),
    accountMasked: String(row['account_masked'] ?? ''),
    nameCheck: nameCheckOf(row['name_check']),
    status: String(row['status']) as ManualPayout['status'],
    takenById: optionalString(row['taken_by']),
    takenByName: personNamed(row['taken_by_name']),
    takenAt: optionalDate(row['taken_at']),
    blockedReason:
      blocked === undefined
        ? undefined
        : (BLOCKED_REASONS.find((reason) => reason === blocked) ?? 'chargeback_review'),
    narration: String(row['narration'] ?? ''),
    bankReference: optionalString(row['bank_reference']),
    fee:
      row['fee_minor'] === null || row['fee_minor'] === undefined
        ? undefined
        : money(row['fee_minor'], currency),
    finishedAt: optionalDate(row['finished_at']),
    finishedByName: personNamed(row['finished_by_name']),
    note: optionalString(row['note']),
  };
}

/** One `staff_manual_payout_totals` row: one currency, never added to another. */
export function mapManualPayoutTotals(row: Row): ManualPayoutTotals {
  const currency = currencyOf(row);
  return {
    currency,
    byHandOn: row['by_hand_on'] === true,
    waitingCount: asInteger(row['waiting_count']),
    waiting: money(row['waiting_minor'], currency),
    paidCount: asInteger(row['paid_count']),
    paid: money(row['paid_minor'], currency),
    fees: money(row['fee_minor'], currency),
    advanced: money(row['advanced_minor'], currency),
  };
}

/** The answer of `staff_take_manual_payout` and `staff_open_payout_account`. */
export function mapAccountNumber(row: Row): PayoutAccountNumber {
  const accountNumber = trimmed(row['account_number']);
  if (accountNumber === '') throw new Error('the server returned no account number');
  return {
    accountNumber,
    holderName: String(row['holder_name'] ?? ''),
    institutionName: String(row['institution_name'] ?? ''),
    rail: railOf(row['rail']),
    takenAt: optionalDate(row['taken_at']),
  };
}

/** One `staff_unchecked_payout_accounts` row. */
export function mapUncheckedAccount(row: Row): UncheckedPayoutAccount {
  return {
    accountId: String(row['account_id']),
    createdAt: new Date(String(row['created_at'])),
    country: trimmed(row['country_code']).toUpperCase(),
    personId: optionalString(row['person_id']),
    personName: personNamed(row['person_name']) ?? '—',
    holderName: String(row['holder_name'] ?? ''),
    rail: railOf(row['rail']),
    institutionName: String(row['institution_name'] ?? ''),
    accountMasked: String(row['account_masked'] ?? ''),
    nameCheck: nameCheckOf(row['name_check']),
    waiting: money(row['waiting_minor'], currencyOf(row)),
  };
}
