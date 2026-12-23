// The pictures on the Meet safety page: read through links signed for them, with no copy left for
// the browser to keep. The storage client is the real one, answered by a stand-in for the server.
// Run with `npm run test -w apps/web-admin`.
import assert from 'node:assert/strict';
import test from 'node:test';

// Before the support file, which puts a stand-in in the library's place.
const { createClient } = await import('@supabase/supabase-js');
await import('./support/console.mjs');
const { SupabaseGateway } = await import('@/lib/supabase/gateway');
const { SupabaseMeetSafetyRepository } = await import('@/lib/supabase/meetSafetyRepository');

/** Signs every path that is asked for, except that it refuses those with "refused" in them. */
async function sign(url, options) {
  assert.match(String(url), /\/object\/sign\/meet-media$/);
  const { paths, expiresIn } = JSON.parse(options.body);
  assert.equal(expiresIn, 300);
  const answer = paths.map((path) =>
    path.includes('refused')
      ? { path, signedURL: null, error: 'Either the object does not exist or you do not have access to it' }
      : { path, signedURL: `/object/sign/meet-media/${path}?token=t`, error: null },
  );
  return new Response(JSON.stringify(answer), { headers: { 'content-type': 'application/json' } });
}
const client = createClient('https://project.example', 'anon', {
  auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
  global: { fetch: sign },
});
const repository = new SupabaseMeetSafetyRepository(new SupabaseGateway(client, ''));

test('a picture is fetched so that the browser keeps no copy of it', async (t) => {
  const asked = [];
  t.mock.method(globalThis, 'fetch', async (url, options) => {
    asked.push({ url: String(url), ...options });
    return String(url).includes('deleted')
      ? new Response('{"error":"not_found"}', { status: 400 })
      : new Response('a picture', { headers: { 'content-type': 'image/webp' } });
  });

  const pictures = await repository.openPictures(['e/1.webp', 'e/refused.webp', 'e/deleted.webp']);
  assert.equal(await pictures[0].text(), 'a picture');
  assert.equal(pictures[0].type, 'image/webp');
  assert.deepEqual(pictures.slice(1), [null, null]);
  assert.deepEqual(asked, [
    {
      url: 'https://project.example/storage/v1/object/sign/meet-media/e/1.webp?token=t',
      cache: 'no-store',
      referrerPolicy: 'no-referrer',
    },
    {
      url: 'https://project.example/storage/v1/object/sign/meet-media/e/deleted.webp?token=t',
      cache: 'no-store',
      referrerPolicy: 'no-referrer',
    },
  ]);
});

test('a picture lost with the connection is not called gone', async (t) => {
  t.mock.method(globalThis, 'fetch', async () => {
    throw new TypeError('Failed to fetch');
  });
  await assert.rejects(repository.openPictures(['e/1.webp']), { code: 'ERR_NETWORK' });
});
