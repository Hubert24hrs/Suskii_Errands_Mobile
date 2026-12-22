// Which pages a visitor may open, and coming back after signing in (S1, 2026-12-22). The pages
// themselves are tested in tests/web-smoke.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { beforeEach, test } from 'node:test';

import {
  forgetSignInReturn,
  isOpenPage,
  isSignInStep,
  rememberSignInReturn,
  signInReturn,
} from '../src/lib/signInReturn.ts';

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

test('home, sign-in, the way back from the bank and the request form are open; the rest needs an account', () => {
  for (const page of ['/en', '/en/', '/en/auth', '/en/pay/return', '/en/requests/new']) assert.equal(isOpenPage(page, 'en'), true, page);
  for (const page of ['/en/requests', '/en/requests/req-1/pay', '/en/address', '/en/settings', '/en/provider', '/en/authors']) {
    assert.equal(isOpenPage(page, 'en'), false, page);
  }
});

test('the page somebody left to sign in is kept, with its query, until it is forgotten', () => {
  rememberSignInReturn('/en/requests/req-1?tab=chat', 'en');
  assert.equal(signInReturn('en'), '/en/requests/req-1?tab=chat');
  // Signing in goes through several pages, and each may ask.
  assert.equal(signInReturn('en'), '/en/requests/req-1?tab=chat');
  forgetSignInReturn();
  assert.equal(signInReturn('en'), undefined);
});

test('pressing Sign in again on the sign-in page keeps the page before it', () => {
  rememberSignInReturn('/en/wallet', 'en');
  rememberSignInReturn('/en/auth', 'en');
  rememberSignInReturn('/en/address', 'en');
  assert.equal(signInReturn('en'), '/en/wallet');
  assert.equal(isSignInStep('/en/address', 'en'), true);
});

test('leaving from the home page drops an older page', () => {
  rememberSignInReturn('/en/wallet', 'en');
  rememberSignInReturn('/en', 'en');
  assert.equal(signInReturn('en'), undefined);
});

test('only a page of this site is opened', () => {
  for (const planted of ['https://example.com/en/wallet', '//example.com', 'javascript:alert(1)', '/fr/wallet', '/en', '/en/auth']) {
    globalThis.sessionStorage.setItem('suskii.signInReturn', planted);
    assert.equal(signInReturn('en'), undefined, planted);
  }
});

test('a browser that refuses storage still signs in, ending on the home page', () => {
  const refuse = () => {
    throw new Error('SecurityError');
  };
  useStorage({ getItem: refuse, setItem: refuse, removeItem: refuse });
  rememberSignInReturn('/en/wallet', 'en');
  forgetSignInReturn();
  assert.equal(signInReturn('en'), undefined);
});
