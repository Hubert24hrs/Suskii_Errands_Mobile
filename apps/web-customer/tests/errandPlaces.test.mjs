// Where an errand is, before and after the payment (2026-12-22): a provider sees about a kilometre
// around it until the customer has paid, and the way to the door afterwards.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/site.mjs';

const { mapDirectionsUrl, mapPlaceUrl } = await import('../src/lib/mapLinks.ts');
const { jobRequestFromFeedRow } = await import('../src/lib/supabase/providerRepository.ts');
const { createMockDatabase } = await import('../src/mocks/fixtures.ts');
const { mockBehavior } = await import('../src/mocks/behavior.ts');
const { MockProviderRepository } = await import('../src/mocks/repos/provider.ts');
const { MockRequestRepository } = await import('../src/mocks/repos/requests.ts');

test('the links are the documented ones, with plain decimals', () => {
  assert.equal(
    mapPlaceUrl({ latitude: 6.45, longitude: 3.47 }),
    'https://www.google.com/maps/search/?api=1&query=6.450000,3.470000',
  );
  assert.equal(
    mapDirectionsUrl({ latitude: -1.95, longitude: 0.0000001 }),
    'https://www.google.com/maps/dir/?api=1&destination=-1.950000,0.000000',
  );
});

test('a feed row without a point has none to link to', () => {
  const row = { request_id: 'r-1', category_key: 'shopping', currency: 'NGN', has_destination: true };
  const without = jobRequestFromFeedRow(row);
  assert.deepEqual(without.pickup, { label: '', point: undefined });
  assert.deepEqual(without.destination, { label: '', point: undefined });
  const [lat, lng] = [6.45, 3.47];
  assert.deepEqual(jobRequestFromFeedRow({ ...row, pickup_approx_lat: lat, pickup_approx_lng: lng }).pickup.point, {
    latitude: lat,
    longitude: lng,
  });
});

// The box for an offer asks in this currency, and said naira for a franc errand without amounts.
test('a feed row keeps its currency when it has no amounts', () => {
  const row = { request_id: 'r-1', category_key: 'shopping', currency: 'RWF', preferred_price_minor: null };
  const request = jobRequestFromFeedRow(row);
  assert.equal(request.preferredPrice, undefined);
  assert.equal(request.currency, 'RWF');
});

test('the mock tells a provider as little as the server does', () => {
  mockBehavior.currentUserId = 'user-ada';
  let feed = [];
  new MockProviderRepository(createMockDatabase(), mockBehavior).watchNearbyRequests((r) => (feed = r))();
  const request = feed.find((r) => r.id === 'req-feed-2');
  assert.equal(request.customerId, '');
  assert.equal(request.currency, 'NGN');
  assert.deepEqual(request.pickup, { label: '', point: { latitude: 6.45, longitude: 3.47 } });
});

test('who to ask for on site is for the people of the errand, and for its provider once it is paid for', async () => {
  mockBehavior.latencyMs = 0;
  const db = createMockDatabase();
  const requests = new MockRequestRepository(db, mockBehavior);
  const nameFor = async (userId) => {
    mockBehavior.currentUserId = userId;
    return (await requests.getRequestBusinessDetails('job-p1'))?.onsiteContactName;
  };
  assert.equal(await nameFor('user-ada'), 'Mrs Okafor');
  assert.equal(await nameFor('user-chidi'), 'Mrs Okafor');
  assert.equal(await nameFor('user-keza'), undefined);
  db.requests['job-p1'].status = 'payment_pending';
  assert.equal(await nameFor('user-ada'), undefined);
  assert.equal(await nameFor('user-chidi'), 'Mrs Okafor');
});
