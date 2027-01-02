// The birth date on the ID form (src/lib/birthDate.ts): three parts that stay text all the way.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { repositoryFile } from './support/app.mjs';
import './support/site.mjs';

const { birthDateProblem, birthDateToWire, digitsOnly } = await import('../src/lib/birthDate.ts');
const { default: en } = await import('../src/lib/i18n/en.ts');

const date = (day, month, year) => ({ day, month, year });

test('a day there was goes to the server as it was typed', () => {
  assert.equal(birthDateToWire(date('7', '3', '1990')), '1990-03-07');
  assert.equal(birthDateToWire(date('07', '12', '2001')), '2001-12-07');
  assert.equal(birthDateToWire(date('29', '2', '2000')), '2000-02-29');
  assert.equal(birthDateToWire(date('29', '2', '1996')), '1996-02-29');
  for (const [day, month] of [['31', '1'], ['30', '4'], ['31', '12']]) {
    assert.equal(birthDateProblem(date(day, month, '1985')), undefined);
  }
});

// A moment is another day somewhere else. The day must be the typed one in every zone there is.
test('the day is the same wherever the computer stands', () => {
  const before = process.env.TZ;
  try {
    for (const zone of ['Africa/Lagos', 'Pacific/Kiritimati', 'Pacific/Pago_Pago', 'America/Sao_Paulo', 'UTC']) {
      process.env.TZ = zone;
      assert.equal(birthDateToWire(date('1', '1', '1990')), '1990-01-01', zone);
      // A day that began an hour late there.
      assert.equal(birthDateToWire(date('15', '10', '2000')), '2000-10-15', zone);
    }
  } finally {
    if (before === undefined) delete process.env.TZ;
    else process.env.TZ = before;
  }
  const code = repositoryFile('apps/web-customer/src/lib/birthDate.ts').replace(/^\/\/.*$/gm, '');
  assert.ok(!/\bDate\b/.test(code), 'a JavaScript Date got into it');
});

test('what is not a day is said, and never sent', () => {
  assert.equal(birthDateProblem(date('', '', '')), 'empty');
  assert.equal(birthDateProblem(date('7', '', '1990')), 'empty');
  assert.equal(birthDateProblem(date('7', '3', '')), 'empty');
  assert.equal(birthDateProblem(date('7', '3', '90')), 'yearShort');
  assert.equal(birthDateProblem(date('7', '3', '0090')), 'yearShort');
  for (const [day, month, year] of [
    ['31', '4', '1990'],
    ['30', '2', '2000'],
    ['29', '2', '1900'],
    ['29', '2', '2001'],
    ['0', '5', '1990'],
    ['32', '1', '1990'],
  ]) {
    assert.equal(birthDateProblem(date(day, month, year)), 'impossible', `${day} ${month} ${year}`);
    assert.equal(birthDateToWire(date(day, month, year)), undefined);
  }
  assert.equal(birthDateToWire(date('7', '3', '90')), undefined);
  assert.equal(birthDateToWire(date('7', '13', '1990')), undefined);
});

test('only digits get into a part, and no more than it has', () => {
  assert.equal(digitsOnly('0a7', 2), '07');
  assert.equal(digitsOnly('19905', 4), '1990');
  assert.equal(digitsOnly('\u0661\u0662', 2), '');
});

test('the months are the twelve, by their names', () => {
  const { birthMonths } = en.provider.kyc;
  assert.equal(birthMonths.length, 12);
  assert.deepEqual(
    birthMonths,
    birthMonths.map((_, i) => new Intl.DateTimeFormat('en-GB', { month: 'long', timeZone: 'UTC' }).format(Date.UTC(2000, i, 15))),
  );
});
