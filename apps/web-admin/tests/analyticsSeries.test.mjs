// Unit tests for the analytics figures. Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { codesInScope } from '../src/lib/access.ts';
import { ANALYTICS_COUNTRIES, ANALYTICS_METRICS, figureText } from '../src/lib/analyticsSeries.ts';
import { dict } from '../src/lib/i18n.ts';
import { formatMoney } from '../src/lib/money.ts';

const text = (metric, value, currency) => figureText({ metric, currency }, value, formatMoney);

test('an amount is shown in its currency, not in the smallest unit', () => {
  assert.equal(text('gmv', 5_000_000, 'NGN'), '₦50,000.00');
  // The franc has no smaller unit, so nothing is divided.
  assert.equal(text('gmv', 5_000_000, 'RWF'), 'RWF 5,000,000');
  assert.equal(text('gmv', 0, 'NGN'), '₦0.00');
});

test('a rate reads as a percentage and a count as a plain number', () => {
  assert.equal(text('offer_acceptance_rate', 62.5, 'NGN'), '62.5%');
  assert.equal(text('dispute_rate', 0, 'RWF'), '0%');
  assert.equal(text('jobs_completed', 1250, 'NGN'), '1,250');
});

test('an officer limited to Rwanda is offered Rwanda alone, and starts there', () => {
  // analytics_report leaves out every other country's rows, and a day without a row reads as 0.
  assert.deepEqual(codesInScope(ANALYTICS_COUNTRIES, ['RW']), ['RW']);
  assert.deepEqual(codesInScope(ANALYTICS_COUNTRIES, null), ANALYTICS_COUNTRIES);
  // Their country is not open: the page says so and asks for nothing.
  assert.deepEqual(codesInScope(ANALYTICS_COUNTRIES, ['KE']), []);
  assert.ok(dict.analytics.noOpenCountry);
});

test('the page offers both open countries, and names every metric it offers', () => {
  assert.deepEqual(ANALYTICS_COUNTRIES, ['NG', 'RW']);
  for (const country of ANALYTICS_COUNTRIES) assert.ok(dict.dashboard.countries[country], country);
  assert.deepEqual([...ANALYTICS_METRICS].sort(), Object.keys(dict.analytics.metrics).sort());
});
