// Unit tests for the rate formatting the money screens use. Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { formatBps } from '../src/lib/money.ts';

test('basis points read as a percentage, with no trailing zeros', () => {
  assert.equal(formatBps(500), '5%');
  assert.equal(formatBps(1000), '10%');
  assert.equal(formatBps(1250), '12.5%');
  assert.equal(formatBps(375), '3.75%');
  assert.equal(formatBps(5), '0.05%');
  assert.equal(formatBps(0), '0%');
  assert.equal(formatBps(10000), '100%');
});

test('a rate that is not a whole number of basis points is refused, not rounded', () => {
  assert.throws(() => formatBps(12.5));
  assert.throws(() => formatBps(Number.NaN));
});
