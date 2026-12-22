// Unit tests for who may decide a proposed change. Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { approvalsLeft, reviewBar } from '../src/lib/configReview.ts';
import { dict } from '../src/lib/i18n.ts';

const change = (over = {}) => ({
  id: 'c1', target: 'commission', targetKey: 'NG', summary: '', proposedValue: {},
  proposedByAdminId: 'a', proposedAt: new Date(), status: 'proposed',
  approvalsRequired: 2, approverIds: [], ...over,
});

test('nobody decides their own proposal', () => {
  assert.equal(reviewBar(change(), 'a'), 'proposed');
  assert.equal(reviewBar(change(), 'b'), null);
});

test('nobody approves one twice, or decides about their own access', () => {
  assert.equal(reviewBar(change({ approverIds: ['b'] }), 'b'), 'signed');
  assert.equal(reviewBar(change({ approverIds: ['b'] }), 'c'), null);
  assert.equal(reviewBar(change({ target: 'admin_user', targetKey: 'b' }), 'b'), 'ownAccess');
  assert.equal(reviewBar(change({ target: 'admin_user', targetKey: 'b' }), 'c'), null);
  // The same id as a key of something else is no bar.
  assert.equal(reviewBar(change({ targetKey: 'b' }), 'b'), null);
});

test('the words follow how many approvals the change still needs', () => {
  assert.equal(approvalsLeft(change()), 2);
  assert.equal(approvalsLeft(change({ approverIds: ['b'] })), 1);
  assert.equal(approvalsLeft(change({ approvalsRequired: 1 })), 1);
  assert.equal(approvalsLeft(change({ approvalsRequired: undefined, approverIds: undefined })), 1);
  const { bars, count } = dict.config.approval;
  for (const key of ['proposedOne', 'proposedMany', 'ownAccess', 'signed']) assert.ok(bars[key], key);
  assert.match(bars.proposedMany, /\{n\}/);
  assert.match(count, /\{n\}.*\{total\}/);
});
