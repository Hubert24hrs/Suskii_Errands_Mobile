// Unit tests for paying providers by hand (ADR-0066). Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { dict } from '../src/lib/i18n.ts';
import {
  chargeMinor,
  cleanReference,
  looksLikeAccountNumber,
  looksLikeWords,
  numberAtHome,
  payState,
  plainAmount,
  referenceOk,
} from '../src/lib/manualPayouts.ts';
import {
  mapAccountNumber,
  mapManualPayout,
  mapManualPayoutTotals,
  mapUncheckedAccount,
} from '../src/lib/supabase/financeMappers.ts';

const ME = '11111111-1111-4111-8111-111111111111';
const OTHER = '22222222-2222-4222-8222-222222222222';

// staff_manual_payouts as PostgREST returns it: bigint as a number, char(n) space-padded, and null
// where nothing has happened yet.
const row = (over = {}) => ({
  payout_id: '4233e454-f251-463c-8889-477eba772d01',
  created_at: '2026-12-22T09:00:00Z',
  kind: 'job',
  request_id: '0f6b2a52-3c1d-4c8e-9a57-6c2d9e1b7a10',
  amount_minor: 135000,
  currency: 'NGN',
  country_code: 'NG',
  beneficiary_id: OTHER,
  provider_name: 'Test Provider',
  holder_name: 'TEST PROVIDER',
  rail: 'bank',
  institution_name: 'Test Bank',
  account_masked: '******6789',
  name_check: 'matched',
  status: 'requested',
  taken_by: null,
  taken_by_name: null,
  taken_at: null,
  blocked_reason: null,
  narration: 'SUSKII 4233E454',
  bank_reference: null,
  fee_minor: null,
  finished_at: null,
  finished_by_name: null,
  note: null,
  ...over,
});

test('an open payout keeps its amount, its country and what to write on the transfer', () => {
  const view = mapManualPayout(row());
  assert.deepEqual(view.amount, { amountMinor: 135000, currency: 'NGN' });
  assert.equal(view.country, 'NG');
  assert.equal(view.narration, 'SUSKII 4233E454');
  assert.equal(view.takenById, undefined);
  assert.equal(view.takenAt, undefined);
  // Not paid yet is no charge known, which is not a charge of nothing.
  assert.equal(view.fee, undefined);
  assert.equal(payState(view, ME), 'free');
});

test('a payout from Rwanda is mobile money in whole francs', () => {
  const view = mapManualPayout(
    row({ currency: 'RWF', country_code: 'RW', amount_minor: 4500, rail: 'mobile_money', name_check: 'not_available' }),
  );
  assert.deepEqual(view.amount, { amountMinor: 4500, currency: 'RWF' });
  assert.equal(view.rail, 'mobile_money');
  assert.ok(dict.payments.byHand.nameChecks[view.nameCheck]);
});

test('one person pays at a time, and the page knows who', () => {
  const taken = row({ status: 'submitted', taken_by: ME, taken_by_name: 'Me', taken_at: '2026-12-22T10:00:00Z' });
  assert.equal(payState(mapManualPayout(taken), ME), 'mine');
  assert.equal(payState(mapManualPayout(taken), OTHER), 'taken');
  // Taken by somebody whose account is gone: still not free.
  assert.equal(payState(mapManualPayout({ ...taken, taken_by: null }), ME), 'taken');
});

test('a payout the server holds back is never offered, also for a reason this page does not know', () => {
  for (const reason of ['chargeback_review', 'balance_short', 'own_payout', 'something_new']) {
    const view = mapManualPayout(row({ blocked_reason: reason }));
    assert.equal(payState(view, ME), 'blocked', reason);
    assert.ok(dict.payments.byHand.blocked[view.blockedReason], reason);
  }
});

test('a name nobody checked is never shown as checked', () => {
  assert.equal(mapManualPayout(row({ name_check: null })).nameCheck, 'not_available');
  assert.equal(mapManualPayout(row({ name_check: 'something_new' })).nameCheck, 'not_available');
  assert.equal(mapManualPayout(row({ name_check: 'staff' })).nameCheck, 'staff');
});

test('totals are one currency a row, and say whether by hand is still on', () => {
  const totals = mapManualPayoutTotals({
    currency: 'RWF', by_hand_on: false, waiting_count: 1, waiting_minor: 4500, paid_count: 2,
    paid_minor: 9000, fee_minor: 200, advanced_minor: '9200',
  });
  assert.equal(totals.byHandOn, false);
  assert.deepEqual(totals.advanced, { amountMinor: 9200, currency: 'RWF' });
  assert.equal(totals.waitingCount, 1);
});

test('an answer without an account number is a fault, not an empty number to pay to', () => {
  const answer = { account_number: ' 0123456789 ', holder_name: 'TEST', institution_name: 'Bank', rail: 'bank' };
  assert.equal(mapAccountNumber(answer).accountNumber, '0123456789');
  assert.throws(() => mapAccountNumber({ ...answer, account_number: null }));
  assert.throws(() => mapAccountNumber({ ...answer, account_number: '' }));
});

test('an account waiting for its name check names who added it and whose name they gave', () => {
  const view = mapUncheckedAccount({
    account_id: 'a1', created_at: '2026-12-22T09:00:00Z', country_code: 'ng', person_id: OTHER,
    person_name: null, holder_name: 'TEST PROVIDER', rail: 'bank', institution_name: 'Test Bank',
    account_masked: '******6789', name_check: null, currency: 'NGN', waiting_minor: 315000,
  });
  assert.equal(view.country, 'NG');
  assert.deepEqual(view.waiting, { amountMinor: 315000, currency: 'NGN' });
  assert.equal(view.personName, '—');
  // So that nobody is offered a check of their own account.
  assert.equal(view.personId, OTHER);
  assert.equal(view.nameCheck, 'not_available');
});

test('somebody who has not given a name yet is never shown as an empty space', () => {
  // An account that signed up with an email starts with an empty name, not with none.
  const payout = mapManualPayout(
    row({ provider_name: '', taken_by: ME, taken_by_name: ' ', finished_by_name: '' }),
  );
  assert.equal(payout.providerName, '—');
  assert.equal(payout.takenByName, undefined);
  assert.equal(payout.finishedByName, undefined);
  const account = mapUncheckedAccount({
    account_id: 'a1', created_at: '2026-12-23T09:00:00Z', country_code: 'NG', person_id: OTHER,
    person_name: '', holder_name: 'TEST PROVIDER', rail: 'bank', institution_name: 'Test Bank',
    account_masked: '******6789', name_check: null, currency: 'NGN', waiting_minor: 0,
  });
  assert.equal(account.personName, '—');
});

test('a Rwandan mobile money number is typed the way the phone menus take it', () => {
  assert.equal(numberAtHome('mobile_money', 'RW', '250780000002'), '0780000002');
  assert.equal(numberAtHome('mobile_money', 'KE', '254700000002'), '254700000002');
  assert.equal(numberAtHome('bank', 'NG', '2507800000'), '2507800000');
  assert.equal(numberAtHome('bank', 'RW', '250780000002'), '250780000002');
});

test('the amount to paste has no symbol, no comma, and decimals only when there are any', () => {
  assert.equal(plainAmount(135000, 2), '1350');
  assert.equal(plainAmount(135050, 2), '1350.50');
  assert.equal(plainAmount(5, 2), '0.05');
  assert.equal(plainAmount(4500, 0), '4500');
});

test('a charge is read in the currency it was paid in, or refused', () => {
  assert.equal(chargeMinor('26.88', 2), 2688);
  assert.equal(chargeMinor('10', 2), 1000);
  assert.equal(chargeMinor('10.5', 2), 1050);
  assert.equal(chargeMinor('1,500', 0), 1500);
  assert.equal(chargeMinor('1,234,567.8', 2), 123456780);
  // Half typed, on the way to 26.88.
  assert.equal(chargeMinor('26.', 2), 2600);
  assert.equal(chargeMinor('', 2), 0);
  assert.equal(chargeMinor('  ', 0), 0);
  // A comma where the decimal point belongs is asked for again, never read as a hundred times more.
  for (const wrong of ['-5', 'free', '1.234', '1.2.3', '.5', '₦10', '26,88', '1,50', '1234,567']) {
    assert.equal(chargeMinor(wrong, 2), null, wrong);
  }
  assert.equal(chargeMinor('100,00', 0), null);
  // There are no cents in a franc.
  assert.equal(chargeMinor('10.50', 0), null);
});

test('a reference is kept the way the server compares it', () => {
  assert.equal(cleanReference('  ft 26356\t001 '), 'FT 26356 001');
  assert.equal(referenceOk(' ab '), false);
  assert.equal(referenceOk('ab12'), true);
  assert.equal(referenceOk('x'.repeat(101)), false);
});

test('the account number pasted as the reference is noticed, a real reference is not', () => {
  const bank = { accountMasked: '******6789', rail: 'bank' };
  assert.equal(looksLikeAccountNumber('0123456789', bank), true);
  assert.equal(looksLikeAccountNumber(' 0123 456 789 ', bank), true);
  assert.equal(looksLikeAccountNumber('FT0123456789', bank), false);
  assert.equal(looksLikeAccountNumber('26356123456789', bank), false);
  assert.equal(looksLikeAccountNumber('0123456780', bank), false);
  assert.equal(looksLikeAccountNumber('', bank), false);
  // Kept with the country code, typed without it.
  const momo = { accountMasked: '********0002', rail: 'mobile_money' };
  assert.equal(looksLikeAccountNumber('0780000002', momo), true);
  assert.equal(looksLikeAccountNumber('250780000002', momo), true);
});

test('words instead of a receipt number are noticed, a real reference is not', () => {
  assert.equal(looksLikeWords('payment for errand'), true);
  assert.equal(looksLikeWords('sent 1350 today'), true);
  assert.equal(looksLikeWords('FT26358ABCDE'), false);
  assert.equal(looksLikeWords('000013261224183912000123456789'), false);
  assert.equal(looksLikeWords('CI261224.1839.B12345'), false);
  // Too short to record anyway: the button says so, not this.
  assert.equal(looksLikeWords('ok'), false);
});

test('the page says that it moves no money, before and after', () => {
  const words = dict.payments.byHand;
  assert.match(words.intro, /this page does not send any/);
  assert.match(words.movesNothing, /moves no money/);
  assert.match(words.after.sentTick, /^\{amount\} has left our account\./);
  assert.match(words.after.referenceHint, /Session ID/);
});

test('taking a payout says since when, and looking at an account does not', () => {
  const answer = { account_number: '0123456789', holder_name: 'TEST', institution_name: 'Bank', rail: 'bank' };
  assert.equal(mapAccountNumber(answer).takenAt, undefined);
  assert.deepEqual(
    mapAccountNumber({ ...answer, taken_at: '2026-12-22T10:00:00Z' }).takenAt,
    new Date('2026-12-22T10:00:00Z'),
  );
});

test('every outcome has its words, and each says whose money and how much', () => {
  const words = dict.payments.byHand.outcomes;
  assert.deepEqual(Object.keys(words).sort(), ['not_sent', 'paid', 'refused', 'returned']);
  for (const [outcome, text] of Object.entries(words)) {
    assert.match(text.body, /\{name\}/, outcome);
    assert.match(text.done, /\{amount\}/, outcome);
    assert.match(text.done, /\{name\}/, outcome);
  }
  assert.match(words.paid.body, /\{reference\}/);
  // Not every payout that was not sent goes back on the list.
  assert.match(words.not_sent.ended, /\{amount\} to \{name\}.*Do not send it\./);
  // What is told when it could not be saved is all that is left of the form.
  for (const part of ['amount', 'name', 'reference', 'fee']) {
    assert.ok(dict.payments.byHand.notSaved.includes(`{${part}}`), part);
  }
});

test('what the server refuses with has words', () => {
  for (const code of ['ERR_PAYOUT_TAKEN', 'ERR_PAYOUT_BLOCKED', 'ERR_PAYOUT_NOT_FOUND',
    'ERR_PAYOUT_ACCOUNT_NOT_FOUND', 'ERR_BANK_REFERENCE_USED']) {
    assert.ok(dict.errors[code], code);
  }
});
