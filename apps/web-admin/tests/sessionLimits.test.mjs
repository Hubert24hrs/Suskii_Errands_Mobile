// Unit tests for the console's idle and second-factor limits. Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { test } from 'node:test';

import {
  IDLE_LIMIT_MS,
  LAST_ACTIVITY_KEY,
  SECOND_FACTOR_ASK_AT_MS,
  SECOND_FACTOR_MAX_AGE_MS,
  SIGN_OUT_REASON_KEY,
  clearActivity,
  isIdle,
  markActivity,
  readLastActivity,
  secondFactorExpired,
  secondFactorStale,
  setSignOutReason,
  takeSignOutReason,
} from '../src/lib/sessionLimits.ts';

const MINUTE = 60 * 1000;
const HOUR = 60 * MINUTE;

function memoryStorage() {
  const map = new Map();
  return {
    getItem: (key) => (map.has(key) ? map.get(key) : null),
    setItem: (key, value) => void map.set(key, String(value)),
    removeItem: (key) => void map.delete(key),
    map,
  };
}

function brokenStorage() {
  const fail = () => {
    throw new Error('blocked');
  };
  return { getItem: fail, setItem: fail, removeItem: fail };
}

test('signed out after 30 minutes without activity, not before', () => {
  const now = 10 * HOUR;
  assert.equal(IDLE_LIMIT_MS, 30 * MINUTE);
  assert.equal(isIdle(now - 29 * MINUTE, now), false);
  assert.equal(isIdle(now - 30 * MINUTE, now), true);
  assert.equal(isIdle(now - 4 * HOUR, now), true);
});

test('a new code is asked for five minutes before the 12 hour limit', () => {
  const now = 100 * HOUR;
  assert.equal(SECOND_FACTOR_MAX_AGE_MS, 12 * HOUR);
  assert.equal(SECOND_FACTOR_ASK_AT_MS, 12 * HOUR - 5 * MINUTE);
  assert.equal(secondFactorStale(now - 11 * HOUR, now), false);
  assert.equal(secondFactorStale(now - (11 * HOUR + 54 * MINUTE), now), false);
  assert.equal(secondFactorStale(now - (11 * HOUR + 55 * MINUTE), now), true);
  assert.equal(secondFactorStale(now - 13 * HOUR, now), true);
});

test('a session with no authenticator code on record is stale', () => {
  assert.equal(secondFactorStale(0, 100 * HOUR), true);
});

test('signed out once the last code is 12 hours old, asked before that', () => {
  const now = 100 * HOUR;
  // Inside the five minutes the console asks; it signs out only at the limit itself.
  assert.equal(secondFactorExpired(now - (11 * HOUR + 59 * MINUTE), now), false);
  assert.equal(secondFactorStale(now - (11 * HOUR + 59 * MINUTE), now), true);
  assert.equal(secondFactorExpired(now - 12 * HOUR, now), true);
  assert.equal(secondFactorExpired(now - 30 * HOUR, now), true);
  // No code on record is asked for, not signed out.
  assert.equal(secondFactorExpired(0, now), false);
});

test('activity is shared through storage and can be cleared', () => {
  const storage = memoryStorage();
  assert.equal(readLastActivity(storage), null);
  markActivity(storage, 1234);
  assert.equal(storage.map.get(LAST_ACTIVITY_KEY), '1234');
  assert.equal(readLastActivity(storage), 1234);
  clearActivity(storage);
  assert.equal(readLastActivity(storage), null);
});

test('garbage in storage reads as no activity', () => {
  const storage = memoryStorage();
  storage.setItem(LAST_ACTIVITY_KEY, 'soon');
  assert.equal(readLastActivity(storage), null);
  storage.setItem(LAST_ACTIVITY_KEY, '-5');
  assert.equal(readLastActivity(storage), null);
});

test('the sign-out reason is read once', () => {
  const storage = memoryStorage();
  assert.equal(takeSignOutReason(storage), null);
  setSignOutReason(storage, 'idle');
  assert.equal(takeSignOutReason(storage), 'idle');
  assert.equal(takeSignOutReason(storage), null);
  setSignOutReason(storage, 'secondFactor');
  assert.equal(takeSignOutReason(storage), 'secondFactor');
  storage.setItem(SIGN_OUT_REASON_KEY, 'other');
  assert.equal(takeSignOutReason(storage), null);
});

test('blocked storage never throws', () => {
  const storage = brokenStorage();
  assert.equal(readLastActivity(storage), null);
  markActivity(storage, 1);
  clearActivity(storage);
  setSignOutReason(storage, 'idle');
  assert.equal(takeSignOutReason(storage), null);
});
