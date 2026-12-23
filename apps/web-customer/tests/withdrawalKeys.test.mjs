// The key a withdrawal goes out under (2026-12-23): with it lost, the same amount asked for again
// after an answer that never came was a second withdrawal. The sheet is tested in tests/web-smoke.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { beforeEach, test } from 'node:test';

import './support/site.mjs';

const useStorage = (storage) =>
  Object.defineProperty(globalThis, 'sessionStorage', { value: storage, configurable: true });
let loads = 0;
/** The site as a page that was just loaded has it: only what the tab kept is still there. */
const loaded = () => import(`../src/lib/withdrawalKeys.ts?load=${(loads += 1)}`);

beforeEach(() => {
  const kept = new Map();
  useStorage({
    getItem: (key) => kept.get(key) ?? null,
    setItem: (key, value) => kept.set(key, String(value)),
    removeItem: (key) => kept.delete(key),
  });
});

const FIVE = 'wallet:500000:NGN';
const MINUTE = 60_000;

test('asked for again without an answer it is the same withdrawal, on a page loaded again too', async () => {
  const before = await loaded();
  const key = before.withdrawalKey(FIVE);
  assert.match(key, /^[0-9a-f-]{36}$/);
  assert.equal(before.withdrawalKey(FIVE), key);
  const { withdrawalKey } = await loaded();
  assert.notEqual(withdrawalKey, before.withdrawalKey);
  assert.equal(withdrawalKey(FIVE), key);
});

test('another amount, currency or balance is another withdrawal', async () => {
  const { withdrawalKey } = await loaded();
  const names = [FIVE, 'wallet:400000:NGN', 'wallet:500000:RWF', 'referrals:500000:NGN'];
  assert.equal(new Set(names.map((name) => withdrawalKey(name))).size, names.length);
});

test('once made it is over, and the others wait on', async () => {
  const { forgetWithdrawalKey, withdrawalKey } = await loaded();
  const [five, four] = [withdrawalKey(FIVE), withdrawalKey('wallet:400000:NGN')];
  forgetWithdrawalKey(FIVE);
  assert.notEqual(withdrawalKey(FIVE), five);
  assert.equal(withdrawalKey('wallet:400000:NGN'), four);
});

test('an hour after it was last tried it is another withdrawal', async () => {
  const { withdrawalKey } = await loaded();
  const key = withdrawalKey(FIVE, 0);
  assert.equal(withdrawalKey(FIVE, 59 * MINUTE), key);
  assert.equal(withdrawalKey(FIVE, 118 * MINUTE), key);
  assert.notEqual(withdrawalKey(FIVE, 178 * MINUTE), key);
});

test('a browser that refuses storage keeps it as long as the page, and nothing readable is nothing', async () => {
  for (const planted of ['', 'not json', '[]', '7', `{"${FIVE}":{}}`, `{"${FIVE}":null}`]) {
    globalThis.sessionStorage.setItem('suskii.withdrawalKeys', planted);
    const { withdrawalKey } = await loaded();
    assert.match(withdrawalKey(FIVE), /^[0-9a-f-]{36}$/, planted);
  }
  const refuse = () => {
    throw new Error('SecurityError');
  };
  useStorage({ getItem: refuse, setItem: refuse, removeItem: refuse });
  const { forgetWithdrawalKey, withdrawalKey } = await loaded();
  const key = withdrawalKey(FIVE);
  assert.equal(withdrawalKey(FIVE), key);
  forgetWithdrawalKey(FIVE);
  assert.notEqual(withdrawalKey(FIVE), key);
});
