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

test('nobody says yes or no to their own proposal, or to their own access', () => {
  for (const approve of [true, false]) {
    assert.equal(reviewBar(change(), 'a', approve), 'proposed');
    assert.equal(reviewBar(change(), 'b', approve), null);
    const access = change({ target: 'admin_user', targetKey: 'b' });
    assert.equal(reviewBar(access, 'b', approve), 'ownAccess');
    assert.equal(reviewBar(access, 'c', approve), null);
    // The same id as a key of something else is no bar.
    assert.equal(reviewBar(change({ targetKey: 'b' }), 'b', approve), null);
  }
});

test('whoever approved a change first may still refuse it, and not approve it twice', () => {
  const signed = change({ approverIds: ['b'] });
  assert.equal(reviewBar(signed, 'b', true), 'signed');
  assert.equal(reviewBar(signed, 'b', false), null);
  assert.equal(reviewBar(signed, 'c', true), null);
  assert.match(dict.config.approval.bars.signed, /can still reject it/);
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
