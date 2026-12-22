// Where the provider of a running job is (job_live_position, and `provider.location` on the job's channel).
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { afterEach, beforeEach, mock, test } from 'node:test';

import './support/site.mjs';

const { POSITION_REFRESH_MS, SupabaseTrackingRepository } = await import(
  '../src/lib/supabase/trackingRepository.ts'
);

const START = Date.parse('2026-12-22T10:00:00Z');

/** Answers with [rows], or refuses while [down]; [ping] is the provider's phone sending a position. */
class Gateway {
  rows = [];
  down = false;
  asked = [];
  left = 0;
  async rpc(fn, args) {
    this.asked.push([fn, args]);
    if (this.down) throw new Error('offline');
    return this.rows;
  }
  watchBroadcast(topic, event, onPayload) {
    this.joined = [topic, event];
    this.ping = onPayload;
    return () => {
      this.left += 1;
    };
  }
}

let gateway;
let seen;
let stop;
const settle = () => new Promise((resolve) => setImmediate(resolve));
const pass = async (ms) => {
  mock.timers.tick(ms);
  await settle();
};
const watch = async () => {
  stop = new SupabaseTrackingRepository(gateway).watchProviderLocation('job-1', (p) =>
    seen.push([p.point.latitude, p.point.longitude, (Date.now() - p.at.getTime()) / 1000]),
  );
  await settle();
};

beforeEach(() => {
  mock.timers.enable({ apis: ['setInterval', 'Date'], now: START });
  gateway = new Gateway();
  seen = [];
});
afterEach(() => {
  stop?.();
  mock.timers.reset();
});

test('the map opens with the last place they were seen, and how long ago', async () => {
  gateway.rows = [{ lat: 6.4985, lng: 3.349, seconds_ago: 90 }];
  await watch();
  assert.deepEqual(gateway.asked, [['job_live_position', { p_request_id: 'job-1' }]]);
  assert.deepEqual(gateway.joined, ['job:job-1', 'provider.location']);
  assert.deepEqual(seen, [[6.4985, 3.349, 90]]);
});

test('a position from their phone comes at once, and an older answer does not undo it', async () => {
  gateway.rows = [{ lat: 6.4985, lng: 3.349, seconds_ago: 90 }];
  await watch();
  gateway.ping({ lat: 6.4999, lng: 3.35, accuracy_m: 8 });
  assert.deepEqual(seen.at(-1), [6.4999, 3.35, 0]);
  await pass(POSITION_REFRESH_MS);
  assert.equal(gateway.asked.length, 2, 'quiet for twenty seconds, so it asks');
  assert.equal(seen.length, 2, 'the answer is the older place');
  gateway.rows = [{ lat: 6.501, lng: 3.351, seconds_ago: 3 }];
  await pass(POSITION_REFRESH_MS);
  assert.deepEqual(seen.at(-1), [6.501, 3.351, 3]);
});

test('while their phone keeps sending, nothing is asked', async () => {
  await watch();
  assert.deepEqual(seen, [], 'nothing before they set off');
  for (let i = 0; i < 6; i += 1) {
    await pass(5000);
    gateway.ping({ lat: 6.5 + i / 1000, lng: 3.35 });
  }
  assert.equal(seen.length, 6);
  assert.equal(gateway.asked.length, 1);
});

test('what is not a place is left out', async () => {
  await watch();
  gateway.ping({ lat: '6.5', lng: 3.35 });
  gateway.ping({ lat: 96.5, lng: 3.35 });
  gateway.ping({});
  assert.deepEqual(seen, []);
});

test('without a connection it asks again, and stopping ends everything', async () => {
  gateway.down = true;
  await watch();
  gateway.down = false;
  gateway.rows = [{ lat: -1.9441, lng: 30.0619, seconds_ago: 10 }];
  await pass(POSITION_REFRESH_MS);
  assert.deepEqual(seen, [[-1.9441, 30.0619, 10]]);
  stop();
  assert.equal(gateway.left, 1);
  await pass(5 * POSITION_REFRESH_MS);
  gateway.ping({ lat: 6.5, lng: 3.35 });
  assert.equal(gateway.asked.length, 2);
  assert.equal(seen.length, 1);
});
