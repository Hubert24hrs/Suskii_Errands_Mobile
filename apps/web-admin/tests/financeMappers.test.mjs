// Unit tests for the finance row mappers. Run: npm test -w apps/web-admin
// (node --test with --experimental-strip-types; the mapper has type-only imports).
//
// The figures in the ADR-0040 tests are the ones supabase/tests/database/100_service_charge_test.sql
// asserts against the real functions: a 100,000.00 NGN job, so the mappers are checked against
// what the server actually returns rather than against numbers made up for the test.
import assert from 'node:assert/strict';
import { test } from 'node:test';

import {
  asInteger,
  mapCustomerPaymentAmounts,
  mapDisputeResolutionQuote,
  mapPartyHistory,
  mapFinanceSummaryRow,
  mapPaymentException,
  mapPayoutAmounts,
  mapStalledJob,
  mapStuckPayout,
  mapWithdrawalAmounts,
  pickResolutionRefund,
  sortPaymentExceptions,
} from '../src/lib/supabase/financeMappers.ts';

const summaryRow = {
  country_code: 'RW',
  currency: 'RWF',
  payments_count: 9,
  collected_minor: 184000,
  gateway_fees_minor: '5520',
  commission_minor: 18400,
  provider_share_minor: 165600,
  refunded_minor: 0,
  payouts_succeeded_count: 5,
  payouts_succeeded_minor: 97200,
  payouts_failed_count: 0,
  payouts_in_flight_minor: 21600,
  held_now_minor: 46800,
  open_exceptions: 1,
  service_charge_minor: 9200,
  commission_revenue_minor: 12000,
  service_charge_revenue_minor: 6000,
  processing_fees_minor: 7044,
  net_revenue_minor: 10956,
};

test('summary row keeps every amount in its own currency as integer minor units', () => {
  const v = mapFinanceSummaryRow(summaryRow);
  assert.equal(v.country, 'RW');
  assert.equal(v.currency, 'RWF');
  assert.deepEqual(v.collected, { amountMinor: 184000, currency: 'RWF' });
  assert.deepEqual(v.gatewayFees, { amountMinor: 5520, currency: 'RWF' });
  assert.deepEqual(v.commission, { amountMinor: 18400, currency: 'RWF' });
  assert.deepEqual(v.providerShare, { amountMinor: 165600, currency: 'RWF' });
  assert.equal(v.paymentsCount, 9);
  assert.equal(v.payoutsSucceededCount, 5);
  assert.equal(v.openExceptions, 1);
  for (const key of ['collected', 'serviceCharge', 'gatewayFees', 'commission', 'providerShare',
    'refunded', 'commissionRevenue', 'serviceChargeRevenue', 'processingFees', 'netRevenue',
    'payoutsSucceeded', 'payoutsInFlight', 'heldNow']) {
    assert.ok(Number.isInteger(v[key].amountMinor), key);
    assert.equal(v[key].currency, 'RWF', key);
  }
});

test('summary row trims space-padded char(n) codes and upper-cases them', () => {
  const v = mapFinanceSummaryRow({ ...summaryRow, country_code: 'ng ', currency: 'ngn' });
  assert.equal(v.country, 'NG');
  assert.equal(v.currency, 'NGN');
});

test('summary row treats a null aggregate as zero', () => {
  const v = mapFinanceSummaryRow({ ...summaryRow, refunded_minor: null });
  assert.equal(v.refunded.amountMinor, 0);
});

// What admin_finance_summary returns for the 100,000.00 job: the customer paid 105,000.00, the
// gateway took 1,470.00 and the payout's transfer fee was 53.75, both the platform's.
const ngSummaryRow = {
  ...summaryRow,
  country_code: 'NG',
  currency: 'NGN',
  payments_count: 1,
  collected_minor: 10500000,
  gateway_fees_minor: 147000,
  commission_minor: 1000000,
  provider_share_minor: 9000000,
  service_charge_minor: 500000,
  commission_revenue_minor: 1000000,
  service_charge_revenue_minor: 500000,
  processing_fees_minor: 152375,
  net_revenue_minor: 1347625,
};

test('summary row keeps the two revenue streams, the processing fees and the net apart', () => {
  const v = mapFinanceSummaryRow(ngSummaryRow);
  assert.deepEqual(v.collected, { amountMinor: 10500000, currency: 'NGN' });
  assert.deepEqual(v.serviceCharge, { amountMinor: 500000, currency: 'NGN' });
  assert.deepEqual(v.commissionRevenue, { amountMinor: 1000000, currency: 'NGN' });
  assert.deepEqual(v.serviceChargeRevenue, { amountMinor: 500000, currency: 'NGN' });
  assert.deepEqual(v.processingFees, { amountMinor: 152375, currency: 'NGN' });
  assert.deepEqual(v.netRevenue, { amountMinor: 1347625, currency: 'NGN' });
  assert.deepEqual(v.providerShare, { amountMinor: 9000000, currency: 'NGN' });
});

test('summary row shows the server\'s net and never works it out from the other lines', () => {
  const v = mapFinanceSummaryRow({ ...ngSummaryRow, net_revenue_minor: '1' });
  assert.equal(v.netRevenue.amountMinor, 1);
});

test('summary row from a backend without the service charge columns is an error, not zeros', () => {
  for (const column of ['service_charge_minor', 'commission_revenue_minor',
    'service_charge_revenue_minor', 'processing_fees_minor', 'net_revenue_minor']) {
    const row = { ...ngSummaryRow };
    delete row[column];
    assert.throws(() => mapFinanceSummaryRow(row), new RegExp(column), column);
  }
});

test('asInteger refuses fractions and non-numbers rather than rounding money', () => {
  assert.equal(asInteger('12500'), 12500);
  assert.equal(asInteger(-3), -3);
  assert.throws(() => asInteger('12.50'));
  assert.throws(() => asInteger('abc'));
  assert.throws(() => asInteger({}));
});

const exceptionRow = {
  id: 42,
  payment_id: '7e0c1b9a-0000-4000-8000-000000000001',
  gateway: 'flutterwave',
  reference: 'SKE-PAY-1',
  kind: 'late_capture',
  amount_minor: 1250000,
  currency: 'NGN',
  detail: { expired_at: '2026-12-01T10:00:00Z' },
  created_at: '2026-12-02T10:00:00Z',
  resolved_at: null,
  resolved_by: null,
  resolution: null,
};

test('exception row maps id to string, amount to Money and nulls to undefined', () => {
  const v = mapPaymentException(exceptionRow);
  assert.equal(v.id, '42');
  assert.equal(v.kind, 'late_capture');
  assert.deepEqual(v.amount, { amountMinor: 1250000, currency: 'NGN' });
  assert.equal(v.createdAt.toISOString(), '2026-12-02T10:00:00.000Z');
  assert.equal(v.resolvedAt, undefined);
  assert.equal(v.resolution, undefined);
  assert.deepEqual(v.detail, { expired_at: '2026-12-01T10:00:00Z' });
});

test('exception with no amount or currency has no Money, and bad detail becomes {}', () => {
  const v = mapPaymentException({
    ...exceptionRow, payment_id: null, amount_minor: null, currency: null, detail: null,
    kind: 'unknown_reference',
  });
  assert.equal(v.amount, undefined);
  assert.equal(v.paymentId, undefined);
  assert.deepEqual(v.detail, {});
});

test('exceptions sort unresolved first, newest first within each group', () => {
  const rows = [
    mapPaymentException({ ...exceptionRow, id: 1, created_at: '2026-12-04T00:00:00Z',
      resolved_at: '2026-12-04T01:00:00Z', resolution: 'done' }),
    mapPaymentException({ ...exceptionRow, id: 2, created_at: '2026-12-01T00:00:00Z' }),
    mapPaymentException({ ...exceptionRow, id: 3, created_at: '2026-12-03T00:00:00Z' }),
    mapPaymentException({ ...exceptionRow, id: 4, created_at: '2026-12-05T00:00:00Z',
      resolved_at: '2026-12-05T01:00:00Z', resolution: 'done' }),
  ];
  assert.deepEqual(sortPaymentExceptions(rows).map((r) => r.id), ['3', '2', '4', '1']);
  assert.deepEqual(rows.map((r) => r.id), ['1', '2', '3', '4'], 'input is not mutated');
});

// ---------------------------------------------------------------------------
// Payments, payouts and withdrawals
// ---------------------------------------------------------------------------

const jobPaymentRow = {
  id: 'pay-1',
  kind: 'job',
  amount_minor: 10500000,
  job_amount_minor: 10000000,
  discount_minor: 0,
  service_charge_bps: 500,
  service_charge_minor: 500000,
  float_minor: 0,
  float_surcharge_minor: 0,
  fee_minor: 147000,
  currency: 'NGN',
  status: 'held',
};

test('a job payment keeps the price, the service charge and the gateway fee as recorded', () => {
  const v = mapCustomerPaymentAmounts(jobPaymentRow);
  const ngn = (amountMinor) => ({ amountMinor, currency: 'NGN' });
  assert.equal(v.purpose, 'job');
  assert.deepEqual(v.total, ngn(10500000));
  assert.deepEqual(v.job, ngn(10000000));
  assert.deepEqual(v.serviceCharge, ngn(500000));
  assert.equal(v.serviceChargeBps, 500);
  assert.deepEqual(v.promoDiscount, ngn(0));
  assert.deepEqual(v.processingFee, ngn(147000));
});

test('a payment the gateway has not confirmed has no fee yet, rather than a zero fee', () => {
  const v = mapCustomerPaymentAmounts({ ...jobPaymentRow, fee_minor: null, status: 'pending' });
  assert.equal(v.processingFee, undefined);
});

test('a promo payment keeps the charge the server put on the price before the promo', () => {
  const v = mapCustomerPaymentAmounts({
    ...jobPaymentRow, amount_minor: 950000, job_amount_minor: 900000, discount_minor: 100000,
    service_charge_bps: '500', service_charge_minor: 50000, fee_minor: null,
  });
  assert.equal(v.total.amountMinor, 950000);
  assert.equal(v.job.amountMinor, 900000);
  assert.equal(v.promoDiscount.amountMinor, 100000);
  assert.equal(v.serviceCharge.amountMinor, 50000);
  assert.equal(v.serviceChargeBps, 500);
});

test('a tip, and a job paid before the service charge, have no rate', () => {
  const tip = mapCustomerPaymentAmounts({
    ...jobPaymentRow, kind: 'tip', amount_minor: 200000, job_amount_minor: 0,
    service_charge_bps: null, service_charge_minor: 0, fee_minor: 2800,
  });
  assert.equal(tip.purpose, 'tip');
  assert.equal(tip.serviceChargeBps, undefined);
  assert.equal(tip.serviceCharge.amountMinor, 0);
  const before = mapCustomerPaymentAmounts({
    ...jobPaymentRow, amount_minor: 10000000, service_charge_bps: null, service_charge_minor: 0,
  });
  assert.equal(before.purpose, 'job');
  assert.equal(before.serviceChargeBps, undefined);
});

test('a payout reaches the provider whole, and its fee is known only once it lands', () => {
  const row = { amount_minor: 9000000, fee_minor: 0, currency: 'NGN', status: 'pending' };
  const inFlight = mapPayoutAmounts(row);
  assert.deepEqual(inFlight.total, { amountMinor: 9000000, currency: 'NGN' });
  assert.equal(inFlight.processingFee, undefined);
  const landed = mapPayoutAmounts({ ...row, fee_minor: 5375, status: 'succeeded' });
  assert.deepEqual(landed.total, { amountMinor: 9000000, currency: 'NGN' });
  assert.deepEqual(landed.processingFee, { amountMinor: 5375, currency: 'NGN' });
  const free = mapPayoutAmounts({ ...row, status: 'succeeded' });
  assert.deepEqual(free.processingFee, { amountMinor: 0, currency: 'NGN' });
});

test('a withdrawal is the amount asked for and nothing else', () => {
  const v = mapWithdrawalAmounts({ amount_minor: '48000', currency: 'RWF ', status: 'requested' });
  assert.deepEqual(v, { total: { amountMinor: 48000, currency: 'RWF' } });
});

// ---------------------------------------------------------------------------
// Disputes
// ---------------------------------------------------------------------------

// dispute_resolution_quote for half back on a 10,000.00 job with a 10% promo: 9,000.00 held for
// the job, 500.00 of service charge on the price agreed.
const quoteRow = {
  currency: 'NGN',
  held_minor: 900000,
  refund_minor: 450000,
  commission_minor: 50000,
  gateway_fee_minor: 0,
  provider_minor: 450000,
  service_charge_refund_minor: 25000,
  customer_refund_minor: 475000,
  service_charge_kept_minor: 25000,
  promo_minor: 50000,
};

test('the quote keeps the decision and what the customer receives as two figures', () => {
  const q = mapDisputeResolutionQuote(quoteRow, 'refund_partial');
  const ngn = (amountMinor) => ({ amountMinor, currency: 'NGN' });
  assert.equal(q.action, 'refund_partial');
  assert.deepEqual(q.heldForJob, ngn(900000));
  assert.deepEqual(q.jobRefund, ngn(450000));
  assert.deepEqual(q.serviceChargeRefund, ngn(25000));
  assert.deepEqual(q.customerRefund, ngn(475000));
  assert.deepEqual(q.releaseToProvider, ngn(450000));
  assert.deepEqual(q.commission, ngn(50000));
  assert.deepEqual(q.serviceChargeKept, ngn(25000));
  assert.deepEqual(q.promoFunded, ngn(50000));
  assert.deepEqual(q.providerGatewayFee, ngn(0));
  assert.notDeepEqual(q.jobRefund, q.customerRefund);
});

test('a quote without the customer\'s refund is an error, never a zero refund', () => {
  for (const column of ['customer_refund_minor', 'service_charge_refund_minor',
    'service_charge_kept_minor', 'promo_minor', 'refund_minor']) {
    const row = { ...quoteRow };
    delete row[column];
    assert.throws(() => mapDisputeResolutionQuote(row, 'refund_partial'), new RegExp(column),
      column);
  }
});

const refundRow = {
  request_id: 'req-1',
  amount_minor: 475000,
  currency: 'NGN',
  reason_code: 'partial_refund',
  status: 'pending',
  created_at: '2026-12-08T10:00:00Z',
};

test('the resolution\'s refund is the one with its key, and carries the charge share', () => {
  const picked = pickResolutionRefund(
    [
      { ...refundRow, reason_code: 'customer_cancelled', amount_minor: 100000 },
      { ...refundRow, request_id: 'req-2', amount_minor: 999 },
      refundRow,
    ],
    'req-1',
    'partial_refund',
  );
  assert.deepEqual(picked, {
    amount: { amountMinor: 475000, currency: 'NGN' },
    status: 'pending',
  });
});

test('the resolution\'s refund prefers one that has not failed, then the newest', () => {
  const picked = pickResolutionRefund(
    [
      { ...refundRow, status: 'failed', created_at: '2026-12-08T12:00:00Z', amount_minor: 1 },
      { ...refundRow, status: 'succeeded', created_at: '2026-12-08T09:00:00Z' },
    ],
    'req-1',
    'partial_refund',
  );
  assert.equal(picked.status, 'succeeded');
  assert.equal(picked.amount.amountMinor, 475000);
  const onlyFailed = pickResolutionRefund(
    [{ ...refundRow, status: 'failed' }],
    'req-1',
    'partial_refund',
  );
  assert.equal(onlyFailed.status, 'failed');
});

test('a resolution that refunded nothing has no refund to show', () => {
  assert.equal(pickResolutionRefund([refundRow], 'req-1', 'release_to_provider'), undefined);
  assert.equal(pickResolutionRefund([], 'req-1', 'partial_refund'), undefined);
});

// dispute_party_history (20261219150200): each side's record on OTHER disputes. The staff count
// arrived later than the rest, so its absence must not read as "none".
test('a party record maps every count and keeps a missing staff count unknown', () => {
  const history = mapPartyHistory({
    customer: {
      jobs_completed: 14,
      disputes_opened: 1,
      disputes_against: 0,
      faults_found: 0,
      refunds_minor_total: 0,
      currency: 'ngn',
      outcomes: { released_to_provider: 1 },
    },
    provider: {
      jobs_completed: '87',
      disputes_opened: 0,
      disputes_against: 2,
      disputes_opened_by_staff: 1,
      faults_found: 1,
      refunds_minor_total: '250000',
      currency: 'NGN',
      outcomes: { partial_refund: 1, dispute_rejected: '1' },
    },
  });
  assert.equal(history.customer.disputesOpenedByStaff, undefined);
  assert.deepEqual(history.customer.refundsTotal, { amountMinor: 0, currency: 'NGN' });
  assert.equal(history.provider.jobsCompleted, 87);
  assert.equal(history.provider.disputesOpenedByStaff, 1);
  assert.deepEqual(history.provider.refundsTotal, { amountMinor: 250000, currency: 'NGN' });
  assert.deepEqual(history.provider.outcomes, { partial_refund: 1, dispute_rejected: 1 });
});

test('an absent side reads as an empty record, not an error', () => {
  const history = mapPartyHistory(null);
  assert.equal(history.provider.jobsCompleted, 0);
  assert.deepEqual(history.provider.outcomes, {});
});

// staff_stuck_payouts as PostgREST returns it: bigint as a number, char(n) space-padded, a payout
// nobody has checked yet with a null last check. The figures are the 2026-12-17 staging payout.
test('a stuck payout keeps its own currency, the ids finance searches by, and no check yet', () => {
  const view = mapStuckPayout({
    payout_id: '4233e454-f251-463c-8889-477eba772d01',
    status: 'pending',
    currency: 'ngn',
    amount_minor: 225000,
    country_code: 'NG ',
    gateway: 'flutterwave',
    gateway_reference: null,
    gateway_transfer_id: '2265063',
    stuck_since: '2026-12-17T06:32:00Z',
    hours_stuck: '61',
    last_checked_at: null,
  });
  assert.deepEqual(view.amount, { amountMinor: 225000, currency: 'NGN' });
  assert.equal(view.country, 'NG');
  assert.equal(view.transferId, '2265063');
  assert.equal(view.reference, undefined);
  assert.equal(view.hoursStuck, 61);
  assert.equal(view.lastCheckedAt, undefined);
  assert.equal(view.stuckSince.toISOString(), '2026-12-17T06:32:00.000Z');
});

// staff_stalled_jobs as PostgREST returns it: integer hours as a number, the job's status as its
// enum text, and a job support has checked before (it came back after another two days).
test('a stalled job keeps its status, its country and when support last checked it', () => {
  const view = mapStalledJob({
    request_id: '0f6b2a52-3c1d-4c8e-9a57-6c2d9e1b7a10',
    status: 'arrived',
    country_code: 'rw',
    stalled_since: '2026-12-05T08:15:00Z',
    hours_stalled: 334,
    last_checked_at: '2026-12-17T08:15:00Z',
  });
  assert.equal(view.requestId, '0f6b2a52-3c1d-4c8e-9a57-6c2d9e1b7a10');
  assert.equal(view.status, 'arrived');
  assert.equal(view.country, 'RW');
  assert.equal(view.hoursStalled, 334);
  assert.equal(view.stalledSince.toISOString(), '2026-12-05T08:15:00.000Z');
  assert.equal(view.lastCheckedAt?.toISOString(), '2026-12-17T08:15:00.000Z');
  const unchecked = mapStalledJob({
    request_id: '0f6b2a52-3c1d-4c8e-9a57-6c2d9e1b7a11',
    status: 'paid_held',
    country_code: 'NG',
    stalled_since: '2026-12-17T08:15:00Z',
    hours_stalled: 50,
    last_checked_at: null,
  });
  assert.equal(unchecked.lastCheckedAt, undefined);
});
