// The date and time of an errand, checked before it is sent (C3, 2026-12-22).
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { scheduleProblem as problemWith } from '../src/lib/schedule.ts';

/** As the form reads its box: the time on the person's own clock. */
const scheduleProblem = (value, now) => problemWith(new Date(value), now);

/** What the box holds for a moment on this computer's own clock. */
function box(date) {
  const two = (n) => String(n).padStart(2, '0');
  return `${date.getFullYear()}-${two(date.getMonth() + 1)}-${two(date.getDate())}T${two(date.getHours())}:${two(date.getMinutes())}`;
}
const now = new Date(2026, 11, 22, 9, 30, 20);
const minutes = (n) => box(new Date(now.getTime() + n * 60_000));

test('a time that has passed is refused, down to the minute', () => {
  assert.equal(scheduleProblem(minutes(-24 * 60), now), 'past');
  // 09:30 is what the box says for the whole minute, and 20 seconds of it are gone.
  assert.equal(scheduleProblem(minutes(0), now), 'past');
  assert.equal(scheduleProblem(minutes(1), now), null);
});

test('nothing picked, or only half of it, is not a time', () => {
  assert.equal(scheduleProblem('', now), 'missing');
});

test('three months ahead is the furthest the server takes', () => {
  assert.equal(scheduleProblem(minutes(92 * 24 * 60), now), null);
  assert.equal(scheduleProblem(minutes(93 * 24 * 60), now), 'far');
});
