// The wallet's lines and payout accounts as the server sends them (V11, B18, 2026-12-22): money
// that did not reach its account said only "Failed", and never why or where it was.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/site.mjs';

const { default: en } = await import('../src/lib/i18n/en.ts');
const { payoutAccountFromRow, walletTransactionFromFeedRow } = await import('../src/lib/supabase/mappers.ts');
const { payoutAccountStatus } = await import('../src/lib/payoutAccounts.ts');
const { notSentText, signedAmountMinor, walletLineLabel } = await import(
  '../src/app/[locale]/(app)/wallet/_shared.ts'
);

const line = (row) =>
  walletTransactionFromFeedRow({
    id: 'withdrawal:1',
    kind: 'payout',
    status: 'failed',
    amount_minor: -60000000,
    currency: 'NGN',
    reference_id: null,
    description_key: 'txnWithdrawal',
    created_at: '2026-12-22T09:00:00Z',
    rejection_reason_key: null,
    ...row,
  });

const BACK = 'The money is back in your balance.';

test('a withdrawal staff refused says why, and that the money is back', () => {
  const refused = (key) => notSentText(en, line({ rejection_reason_key: key }));
  assert.equal(
    refused('withdrawal_name_mismatch'),
    `We did not send it, because the name on the payout account does not match your name. ${BACK}`,
  );
  assert.equal(
    refused('withdrawal_account_invalid'),
    `We did not send it, because the payout account is not valid. Check it, or add another one. ${BACK}`,
  );
  const other = `We could not approve this withdrawal. Contact support if you need help. ${BACK}`;
  assert.equal(refused('withdrawal_rejected_other'), other);
  // Nobody is accused, or told what caught them; and a key from a later server is no gap.
  assert.equal(refused('withdrawal_suspected_fraud'), other);
  assert.equal(refused('something_new'), other);
});

test('a payment the bank turned away says to check the account', () => {
  const failed = line({ id: 'payout:7' });
  assert.equal(
    notSentText(en, failed),
    `The payment did not go through. Check your payout account before you try again. ${BACK}`,
  );
  // Nothing left the balance in the end, so it is not drawn as money out.
  assert.equal(signedAmountMinor(failed), 60000000);
  assert.equal(walletLineLabel(en, failed), 'Withdrawal');
});

test('money that arrived, or is on its way, has no such line', () => {
  for (const row of [
    { status: 'pending' },
    { status: 'pending', description_key: 'txnWithdrawalAwaitingApproval' },
    { status: 'completed' },
    { status: 'completed', kind: 'credit', amount_minor: 1050000, description_key: 'txnJobEarnings' },
  ]) {
    assert.equal(notSentText(en, line(row)), undefined, JSON.stringify(row));
  }
  assert.equal(signedAmountMinor(line({ status: 'completed' })), -60000000);
  assert.equal(walletLineLabel(en, line({ kind: 'credit', description_key: 'txnJobEarnings' })), 'Job earnings');
  assert.equal(walletLineLabel(en, line({ kind: 'tip', description_key: 'txnSomethingNew' })), 'Tip');
});

test('a payout account a person checked is verified, like one the gateway checked', () => {
  const account = payoutAccountFromRow({
    id: 'account-1',
    country_code: 'NG',
    rail: 'bank',
    institution_code: '058',
    account_masked: '******6789',
    holder_name: 'Ada',
    is_default: true,
    verified_at: '2026-12-22T09:00:00Z',
    name_check: 'staff',
    created_at: '2026-12-22T08:00:00Z',
  });
  assert.equal(account.nameCheck, 'staff');
  assert.equal(payoutAccountStatus(account), 'verified');
});
