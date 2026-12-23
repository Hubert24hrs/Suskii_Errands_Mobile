// The money box's text (C2, 2026-12-22): it keeps what somebody typed, and what it shows is always
// the amount it reports. The typing itself, key by key, is tested in tests/web-smoke.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { amountText, amountToMinor, minorToAmountText } from '../src/lib/moneyInput.ts';

const NGN = 2;
const RWF = 0;
/** The amount reported for a text typed one key at a time. */
const typed = (keys, exponent) => {
  let text = '';
  for (const key of keys) text = amountText(text + key, exponent);
  return { text, minor: amountToMinor(text, exponent) };
};

test('typing keeps the text and counts in minor units', () => {
  assert.deepEqual(typed('1500', NGN), { text: '1500', minor: 150000 });
  assert.deepEqual(typed('1500', RWF), { text: '1500', minor: 1500 });
  assert.deepEqual(typed('12.5', NGN), { text: '12.5', minor: 1250 });
  assert.deepEqual(typed('0.05', NGN), { text: '0.05', minor: 5 });
  assert.deepEqual(typed('.5', NGN), { text: '.5', minor: 50 });
  assert.deepEqual(typed('15.', NGN), { text: '15.', minor: 1500 });
});

test('nothing, or only a point, is no amount; nought is nought', () => {
  assert.equal(amountToMinor('', NGN), null);
  assert.equal(amountToMinor('.', NGN), null);
  assert.equal(amountToMinor('0', NGN), 0);
  assert.equal(amountToMinor('.0', RWF), 0);
});

test('what is not part of the amount is left out, so the box shows what it reports', () => {
  assert.deepEqual(typed('1,500', NGN), { text: '1500', minor: 150000 });
  assert.equal(amountText('₦1,500.00', NGN), '1500.00');
  assert.equal(amountText('RWF 1 500', RWF), '1500');
  assert.deepEqual(typed('12.505', NGN), { text: '12.50', minor: 1250 });
  assert.deepEqual(typed('1.2.3', NGN), { text: '1.23', minor: 123 });
});

test('francs have no decimals: .00 is taken as typed, and never makes them a hundred times more', () => {
  assert.deepEqual(typed('1500.00', RWF), { text: '1500.00', minor: 1500 });
  assert.deepEqual(typed('1500.50', RWF), { text: '1500.0', minor: 1500 });
  assert.equal(amountToMinor(amountText('1500.00', RWF), RWF), 1500);
});

test('the longest amount is still an exact integer', () => {
  const { text, minor } = typed('9999999999999999', 3);
  assert.equal(text, '999999999999');
  assert.equal(minor, 999999999999000);
  assert.ok(Number.isSafeInteger(minor));
});

test('an amount from elsewhere reads back as itself', () => {
  for (const [minor, exponent, text] of [
    [150000, NGN, '1500.00'],
    [5, NGN, '0.05'],
    [0, NGN, '0.00'],
    [1500, RWF, '1500'],
  ]) {
    assert.equal(minorToAmountText(minor, exponent), text);
    assert.equal(amountToMinor(text, exponent), minor);
  }
});
