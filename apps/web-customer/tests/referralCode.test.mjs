// A friend's referral code (owner, 2026-12-22): read out of what somebody typed, pasted or came
// through, kept while they sign up, and told apart from the code Google sends somebody back with.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { beforeEach, test } from 'node:test';

import './support/site.mjs';

const {
  forgetReferralCode,
  keepReferralCode,
  keptReferralCode,
  referralCodeFrom,
  referralCodeInQuery,
  referralShareLink,
} = await import('../src/lib/referralLink.ts');
const { forgetPersonInTab } = await import('../src/lib/session.ts');
const { SupabaseGateway } = await import('../src/lib/supabase/gateway.ts');
const { SupabaseReferralRepository } = await import('../src/lib/supabase/referralRepository.ts');
const { MockReferralRepository } = await import('../src/mocks/repos/account.ts');
const { createMockDatabase } = await import('../src/mocks/fixtures.ts');
const { mockBehavior } = await import('../src/mocks/behavior.ts');

const GOOGLE = '3f9a2b4c-7d1e-4c55-9a0b-2f6d8e7c1a90';

beforeEach(() => {
  const kept = new Map();
  globalThis.sessionStorage = new Proxy(
    {
      getItem: (key) => kept.get(key) ?? null,
      setItem: (key, value) => kept.set(key, String(value)),
      removeItem: (key) => kept.delete(key),
    },
    { ownKeys: () => [...kept.keys()], getOwnPropertyDescriptor: () => ({ enumerable: true, configurable: true }) },
  );
  mockBehavior.latencyMs = 0;
});

test('the code is read as people write it, or out of a whole link or message', () => {
  for (const typed of [
    'K7MNP2QR',
    ' k7mn p2qr ',
    referralShareLink('K7MNP2QR'),
    'https://suskiierrand.com/en/referrals?utm=x&code=k7mnp2qr#top',
    'Join me on Suskii. Use my code K7MNP2QR when you sign up: https://suskiierrand.com/en/referrals?code=K7MNP2QR',
  ]) {
    assert.equal(referralCodeFrom(typed), 'K7MNP2QR', typed);
  }
  // Seven letters, an O and a 1, a sentence, nothing.
  for (const typed of ['K7MNP2Q', 'K7MNO2Q1', 'my friend told me', '']) {
    assert.equal(referralCodeFrom(typed), null, typed);
  }
});

test('the code Google sends somebody back with is not a referral', () => {
  assert.equal(referralCodeInQuery(`?code=${GOOGLE}`), null);
  assert.equal(referralCodeInQuery('?code=K7MNP2QR'), 'K7MNP2QR');
  assert.equal(referralCodeInQuery('?other=K7MNP2QR'), null);
});

test('it is kept while they sign up, by any page and by way of Google, until it is used', () => {
  assert.equal(keptReferralCode(), '');
  keepReferralCode('?code=k7mnp2qr');
  // Back from Google, on an address with a code of its own; and on every page after that.
  keepReferralCode(`?code=${GOOGLE}`);
  keepReferralCode('');
  assert.equal(keptReferralCode(), 'K7MNP2QR');
  forgetReferralCode();
  assert.equal(keptReferralCode(), '');
});

test('it goes when somebody signs out: it was about them', () => {
  keepReferralCode('?code=K7MNP2QR');
  forgetPersonInTab();
  assert.equal(keptReferralCode(), '');
});

test('Supabase looks for its own code on every address but an invitation', () => {
  process.env.NEXT_PUBLIC_SUPABASE_URL = 'http://127.0.0.1:1';
  process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY = 'anon-key-for-a-test';
  try {
    for (const [search, looks] of [
      ['?code=K7MNP2QR', false],
      [`?code=${GOOGLE}`, true],
      ['', true],
    ]) {
      globalThis.window = { location: { search } };
      assert.equal(SupabaseGateway.fromEnv().auth.detectSessionInUrl, looks, search);
    }
  } finally {
    delete globalThis.window;
    delete process.env.NEXT_PUBLIC_SUPABASE_URL;
    delete process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  }
});

function gateway({ invitedBy = [] } = {}) {
  const calls = [];
  const reads = [];
  return {
    calls,
    reads,
    currentAuthUserId: async () => 'user-1',
    rpc: async (fn, args) => {
      if (args) calls.push([fn, args]);
      if (fn === 'my_referral_code') return 'K7MNP2QR';
      return fn === 'claim_referral_code' ? 'referral-1' : [];
    },
    selectSingle: async () => ({ country_code: 'NG' }),
    selectList: async (table, columns, options) => {
      reads.push([table, options?.column, options?.value]);
      return table === 'referrals' ? invitedBy : [{ currency_code: 'NGN' }];
    },
  };
}

test('the code goes to the server with its key', async () => {
  const server = gateway();
  await new SupabaseReferralRepository(server).claimCode('K7MNP2QR', 'key-1');
  assert.deepEqual(server.calls, [['claim_referral_code', { p_idempotency_key: 'key-1', p_code: 'K7MNP2QR' }]]);
});

test('whether somebody invited this person is read from their own row', async () => {
  const alone = gateway();
  assert.equal((await new SupabaseReferralRepository(alone).getSummary()).hasReferrer, false);
  assert.deepEqual(
    alone.reads.filter(([table]) => table === 'referrals'),
    [['referrals', 'referee_id', 'user-1']],
  );
  const invited = gateway({ invitedBy: [{ id: 'referral-1' }] });
  assert.equal((await new SupabaseReferralRepository(invited).getSummary()).hasReferrer, true);
});

test('the mock refuses what the server refuses, in its order', async () => {
  const db = createMockDatabase();
  const as = (userId) => new MockReferralRepository(db, { ...mockBehavior, currentUserId: userId });
  const keza = as('user-keza');
  const ada = as('user-ada').codeOf('user-ada');
  for (const [repo, code, refusal] of [
    [keza, 'ADA-7K2', 'ERR_REFERRAL_CODE_NOT_FOUND'],
    [keza, 'ZZZZ9999', 'ERR_REFERRAL_CODE_NOT_FOUND'],
    [keza, keza.codeOf('user-keza'), 'ERR_REFERRAL_SELF'],
    // Ada has posted errands.
    [as('user-ada'), keza.codeOf('user-keza'), 'ERR_REFERRAL_TOO_LATE'],
  ]) {
    await assert.rejects(repo.claimCode(code, `key-${code}`), { code: refusal }, code);
  }
  const before = (await as('user-ada').getSummary()).invitedCount;
  await keza.claimCode(ada, 'one-key');
  // An answer that was lost, asked for again, is the same claim.
  await keza.claimCode(ada, 'one-key');
  assert.equal((await keza.getSummary()).hasReferrer, true);
  assert.equal((await as('user-ada').getSummary()).invitedCount, before + 1);
  await assert.rejects(keza.claimCode(ada, 'another-key'), { code: 'ERR_REFERRAL_ALREADY_ATTRIBUTED' });
});
