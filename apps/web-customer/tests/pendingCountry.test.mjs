// The country of an account made with Google, which a second call sets once the person is back on
// the site (S8, 2026-12-22): when that call failed, the account had no country for good, and every
// errand it posted answered "We couldn't find that".
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/site.mjs';

const { SupabaseAuthRepository } = await import('../src/lib/supabase/authRepository.ts');
const { SupabaseGateway } = await import('../src/lib/supabase/gateway.ts');

const PENDING = 'suskii.pendingCountry';

/** A tab that comes back from Google; `lost` calls get no answer, as on a weak connection. */
function backFromGoogle(t, { country = null, lost = 0 } = {}) {
  const kept = new Map([[PENDING, 'RW']]);
  globalThis.window = {
    sessionStorage: { getItem: (k) => kept.get(k) ?? null, removeItem: (k) => kept.delete(k) },
  };
  t.after(() => delete globalThis.window);
  const profile = { user_id: 'user-1', display_name: 'Aline', country_code: country };
  const asked = [];
  const repository = new SupabaseAuthRepository(
    new SupabaseGateway({
      auth: {
        onAuthStateChange: (listener) => {
          listener('INITIAL_SESSION', { user: { id: 'user-1' } });
          return { data: { subscription: { unsubscribe: () => undefined } } };
        },
        getUser: async () => ({ data: { user: { id: 'user-1' } } }),
      },
      from: () => ({
        select: () => ({ eq: () => ({ maybeSingle: async () => ({ data: { ...profile }, error: null }) }) }),
      }),
      rpc: async (name, args) => {
        asked.push([name, args]);
        if (lost-- > 0) return { data: null, error: new TypeError('Failed to fetch') };
        profile.country_code = args.p_country_code;
        return { data: args.p_country_code, error: null };
      },
    }),
  );
  const openPage = () => new Promise((resolve) => repository.authStateChanges(resolve));
  return { openPage, asked, kept };
}

test('the country chosen before Google is set once the person is back', async (t) => {
  const { openPage, asked, kept } = backFromGoogle(t);
  const { user } = await openPage();
  assert.equal(user.countryCode, 'RW');
  assert.deepEqual(asked, [['set_initial_country', { p_country_code: 'RW' }]]);
  assert.equal(kept.has(PENDING), false);
});

test('a call that is lost is made again on the next page, and the person stays signed in', async (t) => {
  const { openPage, asked, kept } = backFromGoogle(t, { lost: 1 });
  const first = await openPage();
  assert.equal(first.user.displayName, 'Aline');
  assert.equal(kept.get(PENDING), 'RW');
  const second = await openPage();
  assert.equal(second.user.countryCode, 'RW');
  assert.equal(asked.length, 2);
  assert.equal(kept.has(PENDING), false);
});

test('an account that has a country keeps it', async (t) => {
  const { openPage, asked, kept } = backFromGoogle(t, { country: 'NG' });
  const { user } = await openPage();
  assert.equal(user.countryCode, 'NG');
  assert.deepEqual(asked, []);
  assert.equal(kept.has(PENDING), false);
});
