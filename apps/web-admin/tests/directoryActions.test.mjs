// Unit tests for what staff can do to each kind of record in the directory.
// Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { SIGN_OUT_REASONS, directoryActions, memberStatus } from '../src/lib/directoryActions.ts';
import { dict } from '../src/lib/i18n.ts';
import { PERMISSIONS } from '../src/mocks/repos/permissions.ts';

const none = { suspend: false, unsuspend: false, signOut: false };
const suspension = { reason: 'safety_report', at: new Date() };

test('a customer can be signed out and never suspended; a vehicle neither', () => {
  assert.deepEqual(directoryActions('user', {}), { ...none, signOut: true });
  assert.deepEqual(directoryActions('user', { suspension }), { ...none, signOut: true });
  assert.deepEqual(directoryActions('vehicle', {}), none);
  assert.deepEqual(directoryActions('vehicle', { suspension }), none);
});

test('a provider and a business can be suspended, and the suspension ended', () => {
  for (const kind of ['provider', 'business']) {
    assert.deepEqual(directoryActions(kind, {}), { ...none, suspend: true });
    assert.deepEqual(directoryActions(kind, { suspension }), { ...none, unsuspend: true });
  }
});

test('a worker is suspended through their own provider account, so only with one', () => {
  assert.deepEqual(directoryActions('worker', { isProvider: true }), { ...none, suspend: true });
  assert.deepEqual(directoryActions('worker', { isProvider: true, suspension }), { ...none, unsuspend: true });
  // suspend_provider answers ERR_PROVIDER_NOT_FOUND for this one.
  assert.deepEqual(directoryActions('worker', { isProvider: false }), none);
});

test('an invitation or an ended membership does not read as a suspension', () => {
  assert.equal(memberStatus('active', false), 'active');
  assert.equal(memberStatus('invited', false), 'invited');
  assert.equal(memberStatus('removed', false), 'removed');
  assert.equal(memberStatus('active', true), 'suspended');
  for (const status of ['active', 'invited', 'removed', 'suspended']) {
    assert.ok(dict.directory.statuses[status], status);
  }
});

test('every reason for signing out is one the server takes, with its words', () => {
  for (const key of SIGN_OUT_REASONS) {
    assert.match(key, /^[a-z0-9_]{3,60}$/);
    assert.ok(dict.directory.signOut.reasons[key], key);
  }
  assert.equal(Object.keys(dict.directory.signOut.reasons).length, SIGN_OUT_REASONS.length);
});

test('signing out is offered to the roles the server answers, suspending to super admins', () => {
  assert.deepEqual(PERMISSIONS['directory.signOut'], ['super_admin', 'country_admin', 'support_agent']);
  assert.deepEqual(PERMISSIONS['directory.suspend'], ['super_admin']);
});
