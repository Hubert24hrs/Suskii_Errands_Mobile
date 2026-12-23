// Unit tests for the words and facts of a payment problem. Run: npm test -w apps/web-admin
// The kinds are the CHECK on public.payment_exceptions, the details as the server writes them
// (20261217120000, 20261217150000, 20261218200000, 20261219170000).
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

import { dict } from '../src/lib/i18n.ts';
import {
  PAYMENT_PROBLEM_KINDS,
  heldPayoutId,
  problemFacts,
  problemPayoutId,
  problemTextKey,
  transferReference,
} from '../src/lib/paymentProblems.ts';

const words = dict.finance.exceptions;

test('every kind the server can write has a name and says what to do', () => {
  const expected = [
    'late_capture', 'amount_mismatch', 'currency_mismatch', 'unknown_reference',
    'customer_overcharged', 'refund_outcome_unknown', 'refund_failed', 'payout_held',
    'payout_paid_after_end', 'chargeback_contest', 'chargeback_needs_review', 'earnings_recognise_failed',
    'float_release_failed',
  ];
  assert.deepEqual([...PAYMENT_PROBLEM_KINDS].sort(), [...expected].sort());
  for (const kind of expected) {
    assert.ok(words.kinds[kind], `no name for ${kind}`);
    assert.ok(words.explanations[kind], `no instruction for ${kind}`);
  }
});

test('a late capture reads as what its detail says it is', () => {
  assert.equal(problemTextKey('late_capture', { status: 'refunded' }), 'late_capture');
  const bankTookIt = problemTextKey('late_capture', { status: 'failed', reason: 'charged_back' });
  assert.match(words.explanations[bankTookIt], /do not refund it/);
  const settlesItself = problemTextKey('late_capture', { reason: 'charge_id_unknown' });
  assert.match(words.explanations[settlesItself], /do not refund it by hand/);
  const twice = problemTextKey('late_capture', {
    status: 'held', charge_id: '900099', recorded_charge_id: '900098',
  });
  assert.match(words.explanations[twice], /charged twice/);
});

test('of two charges, the second one is the one to return', () => {
  const facts = problemFacts('late_capture', {
    status: 'held', charge_id: '900099', recorded_charge_id: '900098',
  });
  assert.deepEqual(facts, [
    { key: 'chargeToReturn', value: '900099' },
    { key: 'chargeToKeep', value: '900098' },
  ]);
});

test('resolving warns whenever it lets money move or ends the only alert', () => {
  for (const kind of [
    'chargeback_needs_review', 'refund_outcome_unknown', 'refund_failed', 'payout_held',
    'payout_paid_after_end', 'earnings_recognise_failed', 'float_release_failed',
  ]) {
    assert.ok(words.resolveWarnings[problemTextKey(kind, {})], `no warning for ${kind}`);
  }
  assert.match(words.resolveWarnings.chargeback_needs_review, /lifts the hold/);
  assert.equal(words.resolveWarnings[problemTextKey('amount_mismatch', {})], undefined);
});

test('a payout on hold is released, and closing its row never passes for that', () => {
  assert.equal(heldPayoutId('payout_held', { payout_id: 'p1', reason: 'gateway_not_enabled' }), 'p1');
  assert.equal(heldPayoutId('payout_held', { reason: 'gateway_not_enabled' }), undefined);
  assert.equal(heldPayoutId('refund_failed', { payout_id: 'p1' }), undefined);
  assert.match(words.explanations.payout_held, /release it here/);
  assert.match(words.resolveWarnings.payout_held, /does not pay the provider/);
});

test('a payout paid after it had ended is looked up first, and is not released from its row', () => {
  const detail = { payout_id: 'p1', reason: 'paid_after_it_ended', gateway_reference: '2265', fee_minor: 1000 };
  assert.equal(heldPayoutId('payout_paid_after_end', detail), undefined);
  assert.equal(problemPayoutId('payout_paid_after_end', detail), 'p1');
  const facts = problemFacts('payout_paid_after_end', detail);
  assert.equal(facts.find((f) => f.key === 'transfer')?.value, 'suskii-payout-p1');
  assert.match(words.explanations.payout_paid_after_end, /paid twice/);
  assert.match(words.resolveWarnings.payout_paid_after_end, /paid once more/);
});

test('staff look a payout up by the name the payment company has for it', () => {
  const worker = new URL('../../../supabase/functions/_shared/payments/provider.ts', import.meta.url);
  const [, written] = /return `(suskii-payout-\$\{payoutId\})`;/.exec(readFileSync(worker, 'utf8'));
  assert.equal(transferReference('p1'), written.replace('${payoutId}', 'p1'));
});

test('a kind this console does not know is named, and is not resolved lightly', () => {
  const key = problemTextKey('something_new', {});
  assert.ok(words.explanations[key]);
  assert.ok(words.resolveWarnings[key]);
});

test('the reason is read under each name the server gives it', () => {
  const reason = (kind, detail) => problemFacts(kind, detail).find((f) => f.key === 'reason')?.value;
  assert.equal(reason('refund_failed', { reason: 'gateway_not_enabled' }), 'gateway_not_enabled');
  assert.equal(reason('float_release_failed', { reason_key: 'ERR_INTERNAL' }), 'ERR_INTERNAL');
  const review = problemFacts('chargeback_needs_review', {
    request_id: 'r1', reason_key: 'ERR_CHARGEBACK_NEEDS_REVIEW', why: 'the job carries goods money',
    chargeback_reason: 'fraudulent', fee_minor: 0,
  });
  assert.deepEqual(review.map((f) => f.key), ['reason', 'why', 'bankReason', 'job']);
});

test('what staff need for a refund is there, in the order they need it', () => {
  const facts = problemFacts('refund_outcome_unknown', {
    refund_id: 'rf1', reason: 'gateway_timeout', charge_id: '900102', charge_reference: 'SKE-1',
    reopened_at: '2026-12-20T10:00:00Z', previous_resolution: 'Sent again.', status: 'pending',
  });
  assert.deepEqual(facts.map((f) => f.key), [
    'reason', 'charge', 'paymentReference', 'refund', 'openedAgain', 'lastNote',
  ]);
});

test('an amount in the detail is money, a currency in the same place is text', () => {
  assert.deepEqual(problemFacts('customer_overcharged', { expected: 577500, excess: 8085, charge_id: null }), [
    { key: 'expected', value: '577500', amountMinor: 577500 },
    { key: 'excess', value: '8085', amountMinor: 8085 },
  ]);
  assert.deepEqual(problemFacts('currency_mismatch', { expected: 'NGN' }), [
    { key: 'expected', value: 'NGN' },
  ]);
  assert.deepEqual(problemFacts('unknown_reference', { charge_id: '  ', nested: { a: 1 } }), []);
});

test('every fact the page can show has a label', () => {
  const all = problemFacts('chargeback_needs_review', {
    reason: 'a', why: 'b', chargeback_reason: 'c', charge_id: 'd', charge_reference: 'e',
    refund_id: 'f', payout_id: 'g', request_id: 'h', expected: 1, excess: 2, reopened_at: 'i',
    previous_resolution: 'j',
  }).concat(problemFacts('late_capture', { charge_id: 'a', recorded_charge_id: 'b' }));
  for (const fact of all) assert.ok(words.facts[fact.key], `no label for ${fact.key}`);
});

test('every fraud rule the server raises has a name', () => {
  // The rule keys passed to private.raise_fraud_flag across supabase/migrations.
  for (const rule of [
    'mock_location', 'device_integrity_failed', 'self_dealing_device', 'device_reuse',
    'collusive_pair', 'request_velocity', 'offer_velocity', 'cancellation_abuse',
    'payout_account_reuse', 'payment_chargeback', 'referral_shared_device', 'referral_velocity',
    'meet_photo_reuse', 'meet_photo_reused', 'meet_hold_evasion',
  ]) {
    assert.ok(dict.risk.kinds[rule], `no name for ${rule}`);
  }
});
