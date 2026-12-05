// Unit tests for the finance row mappers. Run: npm test -w apps/web-admin
// (node --test with --experimental-strip-types; the mapper has type-only imports).
import assert from 'node:assert/strict';
import { test } from 'node:test';

import {
  asInteger,
  mapFinanceSummaryRow,
  mapPaymentException,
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
  for (const key of ['collected', 'gatewayFees', 'commission', 'providerShare', 'refunded',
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
