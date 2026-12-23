// A request that could not be sent has to say so, and the Meet safety and Reports pages ask again
// only for that one answer. The errors here are the ones the real library makes of a fetch that
// fails, because it does not pass the browser's own error on. Run with
// `npm run test -w apps/web-admin`.
import assert from 'node:assert/strict';
import test from 'node:test';

// Before the support file, which puts a stand-in in the library's place.
const { createClient } = await import('@supabase/supabase-js');
await import('./support/console.mjs');
const { SupabaseGateway } = await import('@/lib/supabase/gateway');
const { mapSupabaseError } = await import('@/lib/supabase/errors');

const answering = (fetch) =>
  createClient('https://project.example', 'anon', {
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
    global: { fetch },
  });
const offline = answering(async () => {
  throw new TypeError('Failed to fetch');
});
const asError = (body, status) => async () =>
  new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  });

test('a question or a decision that never got there is a lost connection', async () => {
  await assert.rejects(new SupabaseGateway(offline, '').rpc('admin_meet_report_queue'), {
    code: 'ERR_NETWORK',
  });
});

test('so is a picture that could not be asked for', async () => {
  await assert.rejects(new SupabaseGateway(offline, '').signedUrls('meet-media', ['p/1.jpg'], 300), {
    code: 'ERR_NETWORK',
  });
});

test('so is an authenticator code that could not be sent', async () => {
  const { error } = await offline.auth.signInWithPassword({ email: 'a@b.example', password: 'x' });
  assert.equal(mapSupabaseError(error).code, 'ERR_NETWORK');
});

test('an answer that did come is never one', async () => {
  const refused = (body, status) =>
    new SupabaseGateway(answering(asError(body, status)), '').rpc('admin_meet_report_queue');
  await assert.rejects(refused({ message: 'ERR_PERMISSION_DENIED', code: 'P0001' }, 400), {
    code: 'ERR_PERMISSION_DENIED',
  });
  await assert.rejects(refused({ message: 'TypeError: a broken function', code: 'XX000' }, 500), {
    code: 'ERR_UNKNOWN',
  });
  const { error } = await answering(asError({ msg: 'down' }, 503)).auth.signInWithPassword({
    email: 'a@b.example',
    password: 'x',
  });
  assert.equal(mapSupabaseError(error).code, 'ERR_UNKNOWN');
});
