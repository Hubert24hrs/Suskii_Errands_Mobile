// Which notices a person gets before touching a switch: the same answer as the server's.
// Run: npm test -w apps/web-customer
import { test } from 'node:test';
import assert from 'node:assert/strict';

import './support/site.mjs';

const { notificationPreferencesFromRows, notificationPreferenceRows } = await import(
  '../src/lib/supabase/mappers.ts'
);

test('somebody who never touched the switches has pushes and nothing else, as on the server', () => {
  const untouched = notificationPreferencesFromRows([]);
  assert.equal(untouched.push, true);
  assert.equal(untouched.sms, false);
  assert.equal(untouched.email, false);
  assert.equal(untouched.marketing, false);
});

test('the first switch a person changes stores nothing else as on', () => {
  const rows = notificationPreferenceRows('user-1', {
    ...notificationPreferencesFromRows([]),
    push: false,
  });
  assert.equal(rows.length, 4);
  for (const row of rows) assert.equal(row.enabled, false, `${row.channel} ${row.category}`);
});

test('a switch that was turned on stays on', () => {
  const prefs = notificationPreferencesFromRows([
    { channel: 'push', category: 'marketing', enabled: true },
    { channel: 'email', category: 'transactional', enabled: true },
  ]);
  assert.equal(prefs.marketing, true);
  assert.equal(prefs.email, true);
  assert.equal(prefs.sms, false);
});
