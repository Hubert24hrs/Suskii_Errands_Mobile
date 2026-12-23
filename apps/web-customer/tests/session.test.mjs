// When the person signed in to this browser changes, and what of theirs this tab still holds.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/site.mjs';

const { forgetPersonInTab, nextSession, somebodyLeft } = await import('../src/lib/session.ts');

const UNKNOWN = { status: 'unknown' };
const NOBODY = { status: 'signed_out' };
const ADA = { status: 'signed_in', userId: 'ada' };
const KEZA = { status: 'signed_in', userId: 'keza' };

const leaves = (before, userId) => somebodyLeft(before, nextSession(before, userId));

// S2 (2026-12-22): the next person's new errand started from the last person's home address.
test('signing out, or another account taking the place, is somebody leaving', () => {
  assert.deepEqual(nextSession(ADA, null), NOBODY);
  assert.equal(leaves(ADA, null), true);
  assert.deepEqual(nextSession(ADA, 'keza'), KEZA);
  assert.equal(leaves(ADA, 'keza'), true);
});

test('the same person again is nobody new', () => {
  assert.equal(nextSession(ADA, 'ada'), ADA);
  assert.equal(leaves(ADA, 'ada'), false);
  assert.equal(nextSession(NOBODY, null), NOBODY);
});

test('a page that opens, and a visitor who signs in, lose nothing', () => {
  assert.equal(leaves(UNKNOWN, null), false);
  assert.equal(leaves(UNKNOWN, 'ada'), false);
  assert.equal(leaves(NOBODY, 'ada'), false);
});

test("what the tab kept about them goes, and nobody else's storage", (t) => {
  // Its keys are its own properties, as in a browser.
  const storage = {
    'suskii.signInReturn': '/en/wallet',
    'suskii.payReturn': '{}',
    'suskii.requestDraft': '{}',
    'another-library': 'kept',
  };
  Object.defineProperty(storage, 'removeItem', { value: (key) => delete storage[key], enumerable: false });
  const before = Object.getOwnPropertyDescriptor(globalThis, 'sessionStorage');
  Object.defineProperty(globalThis, 'sessionStorage', { value: storage, configurable: true });
  t.after(() => {
    if (before) Object.defineProperty(globalThis, 'sessionStorage', before);
    else delete globalThis.sessionStorage;
  });
  forgetPersonInTab();
  assert.deepEqual(Object.keys(storage), ['another-library']);
});

// The session leaves this browser before the server is told (supabase-js, scope `local`).
test('a sign-out whose request failed on the way has still signed them out', async () => {
  const { SupabaseAuthRepository } = await import('../src/lib/supabase/authRepository.ts');
  const { SupabaseGateway } = await import('../src/lib/supabase/gateway.ts');
  const signOut = (left) =>
    new SupabaseAuthRepository(
      new SupabaseGateway({
        auth: {
          signOut: async () => ({ error: new TypeError('Failed to fetch') }),
          getSession: async () => ({ data: { session: left ? { user: { id: 'ada' } } : null } }),
        },
      }),
    ).signOut();
  await signOut(false);
  await assert.rejects(signOut(true), { code: 'ERR_NETWORK' });
});
