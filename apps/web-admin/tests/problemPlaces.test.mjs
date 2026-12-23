// Unit tests for whose country a payment problem belongs to. Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { dict } from '../src/lib/i18n.ts';
import { problemBar } from '../src/lib/paymentProblems.ts';
import { readProblemPlaces } from '../src/lib/supabase/problemPlaces.ts';

/** What row security leaves for an officer who covers Rwanda alone. */
const rwandaOnly = {
  payments: [{ id: 'pay-rw', payer_id: 'aline' }],
  payouts: [{ id: 'po-rw', beneficiary_id: 'eric' }],
  profiles: [
    { user_id: 'aline', country_code: 'RW' },
    { user_id: 'eric', country_code: 'RW' },
  ],
};

const db = (tables) => ({
  async selectList(table, _columns, { inColumn, inValues }) {
    return tables[table].filter((row) => inValues.includes(row[inColumn]));
  },
});

const problems = [
  { id: 'rwanda', paymentId: 'pay-rw' },
  { id: 'nigeria', paymentId: 'pay-ng' },
  // A withdrawal has no payment. Its payout says whose it is.
  { id: 'withdrawal', payoutId: 'po-rw' },
  // The payment can be read, but the person paid is in another country, and that decides.
  { id: 'abroad', payoutId: 'po-ng', paymentId: 'pay-rw' },
  { id: 'unknown reference' },
];

test('a problem shows its country, or that it is somebody else\'s to settle', async () => {
  const places = await readProblemPlaces(db(rwandaOnly), problems);
  assert.deepEqual(places.get('rwanda'), { kind: 'yours', country: 'RW' });
  assert.deepEqual(places.get('nigeria'), { kind: 'elsewhere' });
  assert.deepEqual(places.get('withdrawal'), { kind: 'yours', country: 'RW' });
  assert.deepEqual(places.get('abroad'), { kind: 'elsewhere' });
  assert.deepEqual(places.get('unknown reference'), { kind: 'nowhere' });
});

test('a payment in reach stays theirs when the payer is from another country', async () => {
  const places = await readProblemPlaces(db({ ...rwandaOnly, profiles: [] }), problems);
  assert.deepEqual(places.get('rwanda'), { kind: 'yours', country: undefined });
});

test('a button is missing only when the server is sure to refuse it, and the row says why', () => {
  const rwanda = ['RW'];
  assert.equal(problemBar({ kind: 'yours', country: 'RW' }, rwanda), undefined);
  assert.equal(problemBar({ kind: 'elsewhere' }, rwanda), 'elsewhere');
  assert.equal(problemBar({ kind: 'nowhere' }, rwanda), 'nowhere');
  assert.equal(problemBar({ kind: 'nowhere' }, null), undefined);
  // Its place could not be read: the server decides.
  assert.equal(problemBar(undefined, rwanda), undefined);

  const words = dict.finance.exceptions;
  for (const bar of ['elsewhere', 'nowhere']) assert.ok(words.bars[bar]);
  // The server gives one answer to both, so the sentence names both.
  assert.match(words.alreadyResolved, /already resolved .*, or .* country you do not cover/);
});
