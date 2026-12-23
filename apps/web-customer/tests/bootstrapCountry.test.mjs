// The start-up answer for a visitor (S1, 2026-12-22): the server has no country for somebody who
// is not signed in, and without one the website stopped at "Something went wrong". And the visitor
// from a country that is not open, who is told so before they make an account (OD-90).
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { countryFromSignals, signUpCountry } from '../src/lib/deviceCountry.ts';
import { bootstrapWithCountry } from '../src/lib/supabase/bootstrapCountry.ts';

const OPEN = [
  { code: 'KE', status: 'beta' },
  { code: 'NG', status: 'live' },
  { code: 'RW', status: 'live' },
];

/** `get_bootstrap`: a country pack only for the profile's country, or else the one named. */
function server({ countries = OPEN, account = null } = {}) {
  const asked = [];
  const ask = async (named) => {
    asked.push(named);
    const code = account?.country_code ?? named;
    const open = countries.some((c) => c.code === code);
    return { countries, country_pack: open ? { code } : null, user: account };
  };
  return { ask, asked };
}

test('a visitor gets the country the browser is in', async () => {
  const { ask, asked } = server();
  const { payload, closedCountry } = await bootstrapWithCountry(ask, 'RW');
  assert.equal(payload.country_pack.code, 'RW');
  assert.equal(closedCountry, undefined);
  assert.deepEqual(asked, ['RW']);
});

test('a visitor from a country that is not open gets the first live one, and is told', async () => {
  const { ask, asked } = server();
  const { payload, closedCountry } = await bootstrapWithCountry(ask, 'GH');
  assert.equal(payload.country_pack.code, 'NG');
  assert.equal(closedCountry, 'GH');
  assert.deepEqual(asked, ['GH', 'NG']);
});

test('a visitor whose country Suskii does not know gets the first live one, with nothing to tell', async () => {
  const { ask } = server();
  const { payload, closedCountry } = await bootstrapWithCountry(ask, null);
  assert.equal(payload.country_pack.code, 'NG');
  assert.equal(closedCountry, undefined);
});

test('with only a trial country open, that one is used', async () => {
  const { ask } = server({ countries: [{ code: 'KE', status: 'beta' }] });
  assert.equal((await bootstrapWithCountry(ask, null)).payload.country_pack.code, 'KE');
});

test("an account's own country is the answer wherever the browser is", async () => {
  const { ask, asked } = server({ account: { country_code: 'RW' } });
  const { payload, closedCountry } = await bootstrapWithCountry(ask, 'GH');
  assert.equal(payload.country_pack.code, 'RW');
  assert.equal(closedCountry, undefined);
  assert.equal(asked.length, 1);
});

test('an account that has no country yet is told like a visitor', async () => {
  const { ask } = server({ account: { country_code: null } });
  assert.equal((await bootstrapWithCountry(ask, 'GH')).closedCountry, 'GH');
});

test('nothing open is nothing, asked at most twice', async () => {
  const none = server({ countries: [] });
  assert.equal(await bootstrapWithCountry(none.ask, 'NG'), null);
  assert.deepEqual(none.asked, ['NG']);
  // An account in a country that has closed: naming another cannot move it.
  const closed = server({ account: { country_code: 'GH' } });
  assert.equal(await bootstrapWithCountry(closed.ask, null), null);
  assert.equal(closed.asked.length, 2);
});

test('the browser names a country by its time zone, or by its language', () => {
  assert.equal(countryFromSignals('Africa/Kigali', ['en-US']), 'RW');
  assert.equal(countryFromSignals('Africa/Lagos', ['en-GB']), 'NG');
  assert.equal(countryFromSignals('Europe/London', ['en-GB', 'en-NG']), 'NG');
  assert.equal(countryFromSignals('Europe/London', ['en-GB', 'en']), null);
  assert.equal(countryFromSignals(undefined, []), null);
});

test('the time zone of Johannesburg names no country: a computer in Kigali can report it', () => {
  assert.equal(countryFromSignals('Africa/Johannesburg', ['en-US']), null);
  assert.equal(countryFromSignals('Africa/Johannesburg', ['rw-RW', 'en']), 'RW');
  assert.equal(countryFromSignals('Africa/Johannesburg', ['en-ZA']), 'ZA');
});

test('a new account starts in the open country they are in, and is never put in another unasked', () => {
  const both = { openCountries: ['NG', 'RW'] };
  assert.equal(signUpCountry('RW', both), 'RW');
  // Nothing says where they are, or it is not open: for them to say.
  assert.equal(signUpCountry(null, both), undefined);
  assert.equal(signUpCountry('GH', { ...both, closedCountry: 'GH' }), undefined);
  // With one country open there is nothing to choose, but a closed one is still told.
  const one = { openCountries: ['NG'] };
  assert.equal(signUpCountry(null, one), 'NG');
  assert.equal(signUpCountry('RW', { ...one, closedCountry: 'RW' }), undefined);
  // Somebody with an account keeps its country.
  assert.equal(signUpCountry(null, { ...both, user: { countryCode: 'RW' } }), 'RW');
});
