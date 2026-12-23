// A typed address, on its way to the `geocode` function and back as a place for the pin (owner,
// 2026-12-22). Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/site.mjs';

const { MAX_ADDRESS_SEARCH, MIN_ADDRESS_SEARCH, addressSearchText } = await import('../src/lib/addressSearch.ts');
const { SupabasePlacesRepository } = await import('../src/lib/supabase/placesRepository.ts');
const { MockPlacesRepository } = await import('../src/mocks/repos/core.ts');
const { createMockDatabase } = await import('../src/mocks/fixtures.ts');
const { mockBehavior } = await import('../src/mocks/behavior.ts');

function geocoder(answer) {
  const asked = [];
  return {
    asked,
    invokeFunction: async (name, body) => {
      asked.push([name, body]);
      return answer;
    },
  };
}

test('an address pasted from a message is one line, as the server takes it', () => {
  assert.equal(addressSearchText('  12 Admiralty Way,\r\n\tLekki   Phase 1\u0007 '), '12 Admiralty Way, Lekki Phase 1');
  assert.equal(addressSearchText(' \n '), '');
  assert.deepEqual([MIN_ADDRESS_SEARCH, MAX_ADDRESS_SEARCH], [3, 200]);
});

test('the search names the country, and gives the address and its place', async () => {
  const server = geocoder({ label: '12 Admiralty Way, Lekki Phase 1, Lagos', lat: 6.4459, lng: 3.475 });
  const found = await new SupabasePlacesRepository(server).searchAddress('admiralty way', {
    countryCode: 'NG',
    language: 'en',
  });
  assert.deepEqual(server.asked, [['geocode', { address: 'admiralty way', country_code: 'NG', language: 'en' }]]);
  assert.deepEqual(found, {
    label: '12 Admiralty Way, Lekki Phase 1, Lagos',
    point: { latitude: 6.4459, longitude: 3.475 },
  });
});

test('nothing found is nothing, never a pin in the sea', async () => {
  for (const answer of [{ label: null, lat: null, lng: null }, {}, { label: 'Somewhere' }]) {
    const found = await new SupabasePlacesRepository(geocoder(answer)).searchAddress('nowhere', { countryCode: 'NG' });
    assert.equal(found, null);
  }
});

test('the mock keeps to the country it is asked about, and to people with an account', async () => {
  const db = createMockDatabase();
  const places = (behavior) => new MockPlacesRepository(db, { ...mockBehavior, latencyMs: 0, ...behavior });
  assert.equal((await places({}).searchAddress('KN 3 Rd', { countryCode: 'RW' }))?.label, 'KN 3 Rd, Kigali');
  assert.equal(await places({}).searchAddress('KN 3 Rd', { countryCode: 'NG' }), null);
  await assert.rejects(places({ visitorsSignIn: true }).searchAddress('KN 3 Rd', { countryCode: 'RW' }), {
    code: 'ERR_UNAUTHENTICATED',
  });
});
