// A visitor's request form, kept while they sign in (C5, 2026-12-22). The form itself is tested in
// tests/web-smoke.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { beforeEach, test } from 'node:test';

import { forgetRequestDraft, keepRequestDraft, keptRequestDraft } from '../src/lib/requestDraft.ts';

const useStorage = (storage) =>
  Object.defineProperty(globalThis, 'sessionStorage', { value: storage, configurable: true });

beforeEach(() => {
  const kept = new Map();
  useStorage({
    getItem: (key) => kept.get(key) ?? null,
    setItem: (key, value) => kept.set(key, String(value)),
    removeItem: (key) => kept.delete(key),
  });
});

const PAGE = '/en/requests/new?service=errands';
const form = {
  accountType: 'individual',
  categoryId: 'errands',
  customLabel: '',
  description: 'Collect a parcel.',
  pickupLabel: 'Post office',
  pickupPoint: { latitude: 6.455, longitude: 3.394 },
  landmark: '',
  destinationLabel: '',
  urgency: 'urgent',
  scheduleMode: 'now',
  scheduledAt: '',
  currency: 'NGN',
  preferredPriceMinor: 150000,
  itemFloatMinor: null,
  declaredValueMinor: null,
};
const MINUTE = 60_000;

test('the form comes back as it was, as often as the page is opened', () => {
  keepRequestDraft(PAGE, form);
  assert.deepEqual(keptRequestDraft(PAGE), form);
  assert.deepEqual(keptRequestDraft(PAGE), form);
});

test('another service starts its own form', () => {
  keepRequestDraft(PAGE, form);
  assert.equal(keptRequestDraft('/en/requests/new?service=cleaning'), undefined);
  assert.equal(keptRequestDraft('/en/requests/new'), undefined);
});

test('it is gone once posted or signed out, and after an hour', () => {
  keepRequestDraft(PAGE, form);
  forgetRequestDraft();
  assert.equal(keptRequestDraft(PAGE), undefined);
  keepRequestDraft(PAGE, form, 0);
  assert.deepEqual(keptRequestDraft(PAGE, 59 * MINUTE), form);
  assert.equal(keptRequestDraft(PAGE, 60 * MINUTE), undefined);
});

test('nothing readable is nothing, and a browser that refuses storage does not stop the form', () => {
  for (const planted of ['', 'not json', 'null', '{}', '{"page":"/en/requests/new?service=errands"}', '[]']) {
    globalThis.sessionStorage.setItem('suskii.requestDraft', planted);
    assert.equal(keptRequestDraft(PAGE), undefined, planted);
  }
  const refuse = () => {
    throw new Error('SecurityError');
  };
  useStorage({ getItem: refuse, setItem: refuse, removeItem: refuse });
  keepRequestDraft(PAGE, form);
  forgetRequestDraft();
  assert.equal(keptRequestDraft(PAGE), undefined);
});
