// Unit tests for the rows behind the Payments page. Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { dict } from '../src/lib/i18n.ts';
import { PAYMENT_KINDS, readPaymentRows } from '../src/lib/supabase/paymentRows.ts';

/** Answers like the gateway: equality, membership, order and limit, over plain arrays. */
function fakeDb(tables) {
  const read = [];
  return {
    read,
    async selectList(table, _columns, options = {}) {
      read.push(table);
      let rows = [...(tables[table] ?? [])];
      if (options.column) rows = rows.filter((r) => r[options.column] === options.value);
      if (options.inColumn) rows = rows.filter((r) => options.inValues.includes(r[options.inColumn]));
      if (options.orderBy) {
        const sign = options.ascending === false ? -1 : 1;
        rows.sort((a, b) => sign * (a[options.orderBy] < b[options.orderBy] ? -1 : 1));
      }
      return options.limit ? rows.slice(0, options.limit) : rows;
    },
  };
}

const withdrawals = Array.from({ length: 250 }, (_, i) => ({
  id: `w${i}`,
  user_id: `u${i}`,
  created_at: new Date(Date.UTC(2026, 0, 1) + i * 3_600_000).toISOString(),
}));
const profiles = withdrawals.map((w) => ({ user_id: w.user_id, display_name: w.user_id, country_code: 'NG' }));
const approvals = [
  { subject_kind: 'withdrawal', subject_id: 'w0', approved_by: 'a', status: 'approved', level: 1 },
  { subject_kind: 'withdrawal', subject_id: 'w0', approved_by: null, status: 'pending', level: 2 },
  { subject_kind: 'withdrawal', subject_id: 'w9', approved_by: 'b', status: 'approved', level: 1 },
  { subject_kind: 'config_change', subject_id: 'w0', approved_by: 'c', status: 'approved', level: 1 },
];

test('one payment is found by its id, however many are newer', async () => {
  const [found, ...rest] = await readPaymentRows(fakeDb({ withdrawals, profiles, approvals }), { id: 'w0' });
  assert.equal(rest.length, 0);
  assert.equal(found.kind, 'withdrawal');
  assert.equal(found.profile.display_name, 'u0');
  // Its own signatures and nothing else's: approving reads them to know how many are missing.
  assert.deepEqual(found.approvals.map((a) => a.approved_by), ['a', null]);
});

test('an id nobody has finds nothing', async () => {
  assert.deepEqual(await readPaymentRows(fakeDb({ withdrawals, profiles, approvals }), { id: 'x' }), []);
});

test('a tab reads its own table, newest first', async () => {
  const db = fakeDb({ withdrawals, profiles, approvals });
  const rows = await readPaymentRows(db, { kind: 'withdrawal' });
  assert.equal(rows.length, 200);
  assert.equal(rows[0].row.id, 'w249');
  assert.deepEqual(db.read, ['withdrawals', 'profiles', 'approvals']);
});

test('every tab has something that can fill it', () => {
  assert.deepEqual(Object.keys(dict.payments.tabs), ['holds', 'payouts', 'withdrawals']);
  assert.deepEqual(PAYMENT_KINDS, ['hold', 'payout', 'withdrawal']);
});
