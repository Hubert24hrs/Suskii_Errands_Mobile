// The address under the map's pin: one lookup once the map has come to rest, none for a nudge, and
// nothing of a spot the pin has left. The app has the same cases
// (apps/mobile/test/app/pin_address_lookup_test.dart).
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { afterEach, beforeEach, mock, test } from 'node:test';

import './support/site.mjs';

const { PinAddressLookup, metresBetween } = await import('../src/lib/pinAddressLookup.ts');

const lekki = { latitude: 6.4459, longitude: 3.475 };
// About 11 m north: a nudge, the same address.
const nudged = { latitude: 6.446, longitude: 3.475 };
// About 1.1 km north: somewhere else.
const moved = { latitude: 6.4559, longitude: 3.475 };

beforeEach(() => mock.timers.enable({ apis: ['setTimeout'] }));
afterEach(() => mock.timers.reset());

/** Lets time go by, in steps, so that what an answer sets off starts when it came. */
const pass = async (ms) => {
  for (let gone = 0; gone < ms; gone += 100) {
    mock.timers.tick(100);
    await new Promise((resolve) => setImmediate(resolve));
  }
};

/** A lookup, and all it asked and said in order. */
const pin = ({ takes = 100, answer = (point) => `at ${point.latitude}` } = {}) => {
  const said = [];
  const lookup = new PinAddressLookup({
    lookUp: async (point) => {
      said.push(`ask ${point.latitude}`);
      await new Promise((resolve) => setTimeout(resolve, takes));
      return answer(point);
    },
    onAddress: (label) => said.push(label),
    onNothing: (left) => said.push(left ? 'none, and it left' : 'none'),
    onWaiting: (waiting) => said.push(waiting ? 'waiting' : 'done'),
  });
  return { lookup, said };
};

test('asks once the map has rested, not while it moves, and says it is waiting all along', async () => {
  const { lookup, said } = pin();
  lookup.settled(lekki);
  await pass(600);
  lookup.settled(moved);
  await pass(600);
  assert.deepEqual(said, ['waiting']);
  await pass(1000);
  assert.deepEqual(said, ['waiting', 'ask 6.4559', 'at 6.4559', 'done']);
});

test('a nudge keeps the address there is', async () => {
  const { lookup, said } = pin();
  lookup.mark(lekki);
  lookup.settled(nudged);
  await pass(2000);
  assert.deepEqual(said, []);
});

test('Use my location asks at once, and wins over a late answer', async () => {
  const { lookup, said } = pin({ takes: 500 });
  lookup.settled(moved);
  await pass(1300);
  void lookup.now(lekki);
  await pass(1000);
  assert.deepEqual(said, ['waiting', 'ask 6.4559', 'ask 6.4459', 'at 6.4459', 'done']);
});

test('a pin that came back is not given the address it left', async () => {
  const { lookup, said } = pin();
  lookup.mark(lekki);
  lookup.settled(moved);
  await pass(600);
  lookup.settled(nudged);
  await pass(2000);
  assert.deepEqual(said, ['waiting', 'done']);
});

test('still waiting when the answer that came was for the spot before', async () => {
  const { lookup, said } = pin({ takes: 500 });
  lookup.mark(lekki);
  lookup.settled(moved);
  await pass(1300);
  lookup.settled(lekki);
  await pass(700);
  assert.deepEqual(said, ['waiting', 'ask 6.4559', 'at 6.4559']);
  await pass(1200);
  assert.deepEqual(said.slice(3), ['ask 6.4459', 'at 6.4459', 'done']);
});

// The last is the map being taken away, which must not leave the page waiting.
test('a spot given with its address drops the lookup before it', async () => {
  for (const given of [lekki, undefined]) {
    for (const wait of [600, 1300]) {
      const { lookup, said } = pin({ takes: 500 });
      lookup.settled(moved);
      await pass(wait);
      lookup.mark(given);
      await pass(2000);
      assert.deepEqual(said.filter((s) => !s.startsWith('ask')), ['waiting', 'done']);
    }
  }
});

test('an address searched for stays while the pin is moved to the right door, and not further', async () => {
  // About 55 m and 220 m north.
  const door = { latitude: 6.4464, longitude: 3.475 };
  const away = { latitude: 6.4479, longitude: 3.475 };
  const { lookup, said } = pin();
  lookup.mark(lekki, 150);
  lookup.settled(door);
  await pass(2000);
  assert.deepEqual(said, []);
  lookup.settled(away);
  await pass(2000);
  // From there on it is an address like any other.
  lookup.settled(door);
  await pass(2000);
  assert.deepEqual(said.filter((s) => s.startsWith('ask')), ['ask 6.4479', 'ask 6.4464']);
});

test('nothing found says whether the pin had left the last address', async () => {
  const { lookup, said } = pin({ answer: () => null });
  lookup.mark(lekki);
  // "Use my location", at home.
  void lookup.now(nudged);
  await pass(200);
  void lookup.now(moved);
  await pass(200);
  assert.deepEqual(
    said.filter((s) => s.startsWith('none')),
    ['none', 'none, and it left'],
  );
});

test('an address that was refused, or never came, counts as nothing found', async () => {
  const refused = pin({
    answer: () => {
      throw new Error('no geocoder');
    },
  });
  void refused.lookup.now(lekki);
  await pass(200);
  assert.deepEqual(refused.said, ['waiting', 'ask 6.4459', 'none, and it left', 'done']);

  const silent = pin({ takes: 60_000 });
  void silent.lookup.now(lekki);
  await pass(9000);
  assert.deepEqual(silent.said, ['waiting', 'ask 6.4459']);
  await pass(1500);
  assert.deepEqual(silent.said.slice(2), ['none, and it left', 'done']);
});

test('metres between two points', () => {
  assert.ok(Math.abs(metresBetween(lekki, nudged) - 11) < 1);
  assert.ok(Math.abs(metresBetween(lekki, moved) - 1112) < 5);
});
