// The page a "Share live trip" link opens (app/[locale]/trip, get_shared_trip).
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/site.mjs';

const { TRIP_SHARE_STATUSES, minutesSince, openInMapsUrl, tripTokenFromHash } = await import(
  '../src/lib/sharedTrip.ts'
);
const { SupabaseSafetyRepository, sharedTripFromRow } = await import(
  '../src/lib/supabase/safetyRepository.ts'
);
const { default: en } = await import('../src/lib/i18n/en.ts');
const { createMockDatabase } = await import('../src/mocks/fixtures.ts');
const { mockBehavior } = await import('../src/mocks/behavior.ts');
const { MockSafetyRepository } = await import('../src/mocks/repos/jobs.ts');

const token = 'ab'.repeat(32);

test('the token is what follows the #, and nothing else passes for one', () => {
  assert.equal(tripTokenFromHash(`#${token}`), token);
  assert.equal(tripTokenFromHash(` #${token}`.trim()), token);
  for (const wrong of ['', '#', '#short', `#${token}?x=1`, `#${token}/..`, `#${'a'.repeat(200)}`]) {
    assert.equal(tripTokenFromHash(wrong), undefined, wrong);
  }
});

test('the age of a position is whole minutes, and never before now', () => {
  const now = new Date('2026-12-22T10:10:00Z');
  assert.equal(minutesSince(new Date('2026-12-22T10:09:01Z'), now), 0);
  assert.equal(minutesSince(new Date('2026-12-22T10:05:00Z'), now), 5);
  assert.equal(minutesSince(new Date('2026-12-22T10:12:00Z'), now), 0);
});

test('a position opens in Google Maps south and west of zero too', () => {
  assert.equal(
    openInMapsUrl({ latitude: -1.9441, longitude: 30.0619 }),
    'https://www.google.com/maps/search/?api=1&query=-1.9441,30.0619',
  );
});

const row = {
  status: 'en_route',
  provider_lat: 6.5,
  provider_lng: 3.3,
  updated_at: '2026-12-22T10:05:00Z',
  destination_lat: 0,
  destination_lng: 0,
  expires_at: '2026-12-22T11:00:00Z',
};

test('a row becomes a trip, and zero is a place', () => {
  const trip = sharedTripFromRow(row);
  assert.deepEqual(trip.provider, { latitude: 6.5, longitude: 3.3 });
  assert.deepEqual(trip.destination, { latitude: 0, longitude: 0 });
  assert.equal(trip.providerAt.toISOString(), '2026-12-22T10:05:00.000Z');
});

test('no position yet, and an errand without a destination', () => {
  const trip = sharedTripFromRow({
    ...row,
    status: 'assigned',
    provider_lat: null,
    provider_lng: null,
    updated_at: null,
    destination_lat: null,
    destination_lng: null,
  });
  assert.equal(trip.provider, undefined);
  assert.equal(trip.providerAt, undefined);
  assert.equal(trip.destination, undefined);
});

test('the server is asked with the token alone, and no row means nothing to show', async () => {
  const calls = [];
  const repository = (answer) =>
    new SupabaseSafetyRepository({
      rpc: async (fn, args) => {
        calls.push([fn, args]);
        return answer;
      },
    });
  assert.equal((await repository([row]).getSharedTrip(token)).status, 'en_route');
  assert.equal(await repository([]).getSharedTrip(token), null);
  assert.deepEqual(calls[0], ['get_shared_trip', { p_token: token }]);
  await repository(true).stopTripShare('share-1');
  assert.deepEqual(calls.at(-1), ['revoke_trip_share', { p_share_id: 'share-1' }]);
});

test('a link whose answer was lost is made again, once, with a new key', async () => {
  const keys = [];
  const made = { share_id: 's2', token: 't', url: 'https://x.test/en/trip#t', expires_at: row.expires_at };
  const answers = [{ share_id: 's1', token: null, url: null, expires_at: row.expires_at }, made];
  const repository = new SupabaseSafetyRepository({
    rpc: async (_fn, args) => {
      keys.push(args.p_idempotency_key);
      return answers.shift();
    },
  });
  const share = await repository.createTripShareLink('job-1', 'first-key-000000000000');
  assert.deepEqual([share.id, share.url], ['s2', made.url]);
  assert.equal(keys.length, 2);
  assert.notEqual(keys[0], keys[1]);
});

test('without an address for the page there is no link, and it is asked for once', async () => {
  let asked = 0;
  const repository = new SupabaseSafetyRepository({
    rpc: async () => {
      asked += 1;
      return { share_id: 's1', token: 't', url: null, expires_at: row.expires_at };
    },
  });
  await assert.rejects(repository.createTripShareLink('job-1', 'first-key-000000000000'), {
    code: 'ERR_FEATURE_UNAVAILABLE',
  });
  assert.equal(asked, 1);
});

test('the demo shares only a paid errand that is running, and takes an SOS in any state', async () => {
  mockBehavior.latencyMs = 0;
  mockBehavior.currentUserId = 'user-ada';
  const db = createMockDatabase();
  const safety = new MockSafetyRepository(db, mockBehavior);
  const states = ['draft', 'agreed', 'payment_pending', 'completed_by_provider', 'confirmed', 'disputed', 'cancelled'];
  for (const status of [...TRIP_SHARE_STATUSES, ...states]) {
    db.requests['req-2'].status = status;
    const link = safety.createTripShareLink('req-2', `share-${status}-000000000000`);
    if (states.includes(status)) await assert.rejects(link, { code: 'ERR_INVALID_STATE' }, status);
    else assert.match((await link).url, /#mock-trip-req-2/, status);
    const alert = await safety.triggerSos({ jobId: 'req-2', idempotencyKey: `sos-${status}-0000000000` });
    assert.equal(alert.status, 'active', status);
  }
  mockBehavior.currentUserId = 'user-keza';
  await assert.rejects(safety.triggerSos({ jobId: 'req-2', idempotencyKey: 'sos-stranger-0000000000' }));
  mockBehavior.currentUserId = 'user-ada';
});

test('every state the server answers in has its sentence', () => {
  for (const status of ['assigned', 'en_route', 'arrived', 'in_progress', 'completed_by_provider']) {
    assert.match(en.sharedTrip.statuses[status], /^The provider .+\.$/);
  }
});
