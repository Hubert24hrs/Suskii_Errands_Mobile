// The other pictures of people in the console, the selfie check and a dispute's files: the page gets
// the files and never a link, so that the browser keeps no copy. As meetPictures.test.mjs, the
// storage client is the real one, answered by a stand-in for the server.
// Run with `npm run test -w apps/web-admin`.
import assert from 'node:assert/strict';
import test from 'node:test';

// Before the support file, which puts a stand-in in the library's place.
const { createClient } = await import('@supabase/supabase-js');
await import('./support/console.mjs');
const { SupabaseGateway } = await import('@/lib/supabase/gateway');
const { SupabaseMeetVerificationRepository } = await import('@/lib/supabase/meetVerificationRepository');
const { SupabaseDisputeRepository } = await import('@/lib/supabase/trustRepository');

/** Signs every path that is asked for, except that it refuses those with "refused" in them. */
async function sign(url, options) {
  const bucket = String(url).split('/object/sign/')[1];
  const { paths } = JSON.parse(options.body);
  const answer = paths.map((path) =>
    path.includes('refused')
      ? { path, signedURL: null, error: 'Either the object does not exist or you do not have access to it' }
      : { path, signedURL: `/object/sign/${bucket}/${path}?token=t`, error: null },
  );
  return new Response(JSON.stringify(answer), { headers: { 'content-type': 'application/json' } });
}
const client = createClient('https://project.example', 'anon', {
  auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
  global: { fetch: sign },
});
const STORE = 'https://project.example/storage/v1/object/sign';
const SELFIE = `${STORE}/meet-verify/v1/selfie.jpg?token=s`;

/** The real gateway, for somebody who has just typed a code. */
const gateway = (more = {}) =>
  Object.assign(Object.create(new SupabaseGateway(client, '')), more);
const freshCode = {
  mfa: {
    getAuthenticatorAssuranceLevel: async () => ({
      data: {
        currentLevel: 'aal2',
        currentAuthenticationMethods: [{ method: 'totp', timestamp: Math.floor(Date.now() / 1000) }],
      },
      error: null,
    }),
  },
};
function selfieCheck() {
  const gw = gateway({ invoke: async () => ({ url: SELFIE, expires_at: '2026-12-23T01:05:00Z' }) });
  Object.defineProperty(gw, 'auth', { value: freshCode });
  return new SupabaseMeetVerificationRepository(gw);
}
const photo = (n, mediaPath) => ({ photoId: `p${n}`, position: n, mediaPath, status: 'approved' });

/** Answers for the store: a file for every link, but not for one with "deleted" in it. */
function store(t) {
  const asked = [];
  t.mock.method(globalThis, 'fetch', async (url, options) => {
    asked.push({ url: String(url), ...options });
    return String(url).includes('deleted')
      ? new Response('{"error":"not_found"}', { status: 400 })
      : new Response(`the file at ${url}`, { headers: { 'content-type': 'image/jpeg' } });
  });
  return asked;
}
const unkept = (url) => ({ url, cache: 'no-store', referrerPolicy: 'no-referrer' });

test('the selfie check gets the pictures themselves, and the browser is told to keep none', async (t) => {
  const asked = store(t);
  const images = await selfieCheck().openImages({
    id: 'v1',
    photos: [photo(0, 'u/0.jpg'), photo(1, 'u/refused.jpg'), photo(2, 'u/deleted.jpg')],
  });
  assert.equal(await images.selfie.text(), `the file at ${SELFIE}`);
  assert.equal(await images.photos[0].image.text(), `the file at ${STORE}/meet-media/u/0.jpg?token=t`);
  assert.deepEqual(images.photos.slice(1).map((p) => [p.photoId, p.image]), [['p1', null], ['p2', null]]);
  assert.equal(images.expiresAt.toISOString(), '2026-12-23T01:05:00.000Z');
  assert.deepEqual(asked, [
    unkept(SELFIE),
    unkept(`${STORE}/meet-media/u/0.jpg?token=t`),
    unkept(`${STORE}/meet-media/u/deleted.jpg?token=t`),
  ]);
  // No link for the page to put anywhere.
  assert.equal(JSON.stringify(images).includes('token='), false);
});

test('without the selfie there is nothing to compare, and the page says so', async (t) => {
  t.mock.method(globalThis, 'fetch', async () => new Response('', { status: 400 }));
  await assert.rejects(selfieCheck().openImages({ id: 'v1', photos: [] }), { name: 'AppError' });
  t.mock.method(globalThis, 'fetch', async () => {
    throw new TypeError('Failed to fetch');
  });
  await assert.rejects(selfieCheck().openImages({ id: 'v1', photos: [] }), { code: 'ERR_NETWORK' });
});

test("a dispute's files are read one by one, from the bucket each lies in", async (t) => {
  const asked = store(t);
  const at = '2026-12-22T09:00:00Z';
  const repository = new SupabaseDisputeRepository(
    gateway({
      rpcRows: async () => [
        { id: 'e1', party: 'customer', kind: 'photo', bucket: 'dispute-evidence', storage_path: 'd/1.jpg', note: null, created_at: at },
        { id: 'e2', party: 'staff', kind: 'note', bucket: null, storage_path: null, note: 'Rang twice', created_at: at },
      ],
      selectList: async () => [
        { id: 'p1', kind: 'delivery', storage_path: 'r/1.jpg', device_captured_at: at },
      ],
    }),
  );
  const [filed, note] = await repository.getEvidence('d1');
  const [proof] = await repository.getProofPhotos('r1');
  assert.deepEqual(
    [filed.file, note.file, proof.file],
    [{ bucket: 'dispute-evidence', path: 'd/1.jpg' }, undefined, { bucket: 'job-proofs', path: 'r/1.jpg' }],
  );
  assert.deepEqual(asked, [], 'the list itself reads no file');

  assert.equal(
    await (await repository.openFile(filed.file)).text(),
    `the file at ${STORE}/dispute-evidence/d/1.jpg?token=t`,
  );
  assert.equal(await repository.openFile({ bucket: 'job-proofs', path: 'refused.jpg' }), null);
  assert.equal(await repository.openFile({ bucket: 'job-proofs', path: 'deleted.jpg' }), null);
  assert.deepEqual(asked, [
    unkept(`${STORE}/dispute-evidence/d/1.jpg?token=t`),
    unkept(`${STORE}/job-proofs/deleted.jpg?token=t`),
  ]);
});
