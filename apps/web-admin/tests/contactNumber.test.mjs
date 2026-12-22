// Unit tests for when staff may ask for a phone number and what a refusal means.
// Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { contactRefusal, mayNeedContact } from '../src/lib/contactNumber.ts';
import { dict } from '../src/lib/i18n.ts';
import { PERMISSIONS } from '../src/mocks/repos/permissions.ts';

test('the job page offers the numbers for a paid job that is not over, and for no other', () => {
  for (const status of ['paid_held', 'assigned', 'en_route', 'arrived', 'in_progress', 'disputed']) {
    assert.ok(mayNeedContact(status), status);
  }
  for (const status of ['draft', 'published', 'agreed', 'payment_pending', 'closed', 'refunded', 'cancelled']) {
    assert.ok(!mayNeedContact(status), status);
  }
});

test('only the roles staff_job_contact answers are offered a number', () => {
  assert.deepEqual(PERMISSIONS['jobs.contact'], ['super_admin', 'country_admin', 'support_agent']);
});

test('a refusal says why, and asking again is offered only when it could work', () => {
  assert.deepEqual(contactRefusal('ERR_PERMISSION_DENIED'), { words: 'refused', retry: false, stale: false });
  // The job moved on, or the alert closed: say so and read the list again.
  assert.deepEqual(contactRefusal('ERR_ILLEGAL_TRANSITION'), { words: 'closed', retry: false, stale: true });
  assert.deepEqual(contactRefusal('ERR_JOB_NOT_FOUND'), { retry: false, stale: true });
  assert.deepEqual(contactRefusal('ERR_SOS_NOT_FOUND'), { retry: false, stale: true });
  assert.deepEqual(contactRefusal('ERR_NETWORK'), { retry: true, stale: false });
  assert.deepEqual(contactRefusal(undefined), { retry: true, stale: false });
});

test('both pages have every sentence the number can need', () => {
  const { customer, provider, refused, closed, hint } = dict.jobs.contact;
  for (const words of [customer, provider]) assert.ok(words.label && words.showCta);
  assert.notEqual(customer.showCta, provider.showCta);
  for (const text of [refused, closed, hint, dict.sos.contact.refused, dict.sos.contact.closed]) {
    assert.ok(text.length > 0);
  }
  assert.ok(dict.errors.ERR_JOB_NOT_FOUND);
});
