// The two limits of an SOS (components/SosButton.tsx): the wait for a position, and the send.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/site.mjs';

const { withDeadline } = await import('../src/lib/deadline.ts');

const never = new Promise(() => {});
const gaveUp = () => {
  throw new Error('gave up');
};

test('an answer in time is the answer, and a failure in time is the failure', async () => {
  assert.equal(await withDeadline(Promise.resolve('here'), 1000, () => 'late'), 'here');
  await assert.rejects(withDeadline(Promise.reject(new Error('refused')), 1000, () => 'late'), /refused/);
});

// B2 (2026-12-22): the browser's own time limit does not run while it asks about the location.
test('a question nobody answers ends when the time is up', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const point = withDeadline(never, 5000, () => undefined);
  const sent = withDeadline(never, 5000, gaveUp);
  t.mock.timers.tick(5000);
  assert.equal(await point, undefined);
  await assert.rejects(sent, /gave up/);
});

test('what fails after the time is up disturbs nobody', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  let fail;
  const sent = withDeadline(new Promise((_, reject) => (fail = reject)), 5000, () => 'late');
  t.mock.timers.tick(5000);
  assert.equal(await sent, 'late');
  fail(new Error('the connection dropped'));
  // An unhandled rejection would end this test run.
  await new Promise((resolve) => setImmediate(resolve));
});
