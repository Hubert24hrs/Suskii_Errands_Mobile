// How the website names what Supabase refuses. The gateway is the real one; only the supabase-js
// client under it is a stand-in, answering as PostgREST does.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/site.mjs';

const { SupabaseGateway } = await import('../src/lib/supabase/gateway.ts');

const gateway = ({ signedIn = true, error }) =>
  new SupabaseGateway({
    auth: {
      getSession: async () => ({ data: { session: signedIn ? { user: { id: 'user-1' } } : null } }),
    },
    rpc: async () => ({ data: null, error }),
  });

const REFUSED = {
  code: '42501',
  message: 'permission denied for function create_request',
  details: null,
  hint: null,
};

// C5 (2026-12-22): a visitor who posted a request read "You do not have permission for this action."
test('refused with nobody signed in, the answer is to sign in', async () => {
  await assert.rejects(gateway({ signedIn: false, error: REFUSED }).rpc('create_request'), {
    code: 'ERR_UNAUTHENTICATED',
  });
});

test('refused to somebody signed in, it is a permission they lack', async () => {
  await assert.rejects(gateway({ error: REFUSED }).rpc('create_request'), { code: 'ERR_PERMISSION_DENIED' });
});

test("a refusal the server named keeps its name, for a visitor too", async () => {
  const error = { code: 'P0001', message: 'ERR_COUNTRY_NOT_SUPPORTED', details: null, hint: null };
  await assert.rejects(gateway({ signedIn: false, error }).rpc('create_request'), {
    code: 'ERR_COUNTRY_NOT_SUPPORTED',
  });
});
