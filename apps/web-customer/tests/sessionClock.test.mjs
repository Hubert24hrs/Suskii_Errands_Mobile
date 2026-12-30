// A sign-in on a device whose clock is wrong: the website's own client, sign-in and supabase-js,
// against a project that answers by its own clock.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/site.mjs';

const { SupabaseGateway } = await import('../src/lib/supabase/gateway.ts');
const { SupabaseAuthRepository } = await import('../src/lib/supabase/authRepository.ts');

const HOUR = 3_600_000;
const part = (value) => Buffer.from(JSON.stringify(value)).toString('base64url');
const settle = (ms = 250) => new Promise((done) => setTimeout(done, ms));

/** supabase-js reads this device's clock itself, so a phone that runs two hours ahead is one whose
 * project is two hours behind. */
class Project {
  renewals = 0;
  reads = 0;
  refused = 0;
  #serial = 0;

  constructor(aheadHours) {
    this.aheadMs = aheadHours * HOUR;
  }

  get now() {
    return Math.floor((Date.now() - this.aheadMs) / 1000);
  }

  session() {
    const serial = ++this.#serial;
    const end = this.now + 3600;
    return {
      access_token: `${part({ alg: 'HS256', typ: 'JWT' })}.${part({ sub: 'u1', exp: end })}.signature${serial}`,
      token_type: 'bearer',
      expires_in: 3600,
      expires_at: end,
      refresh_token: `refresh-${serial}`,
      user: { id: 'u1', aud: 'authenticated', app_metadata: {}, user_metadata: {}, created_at: '2026-12-01T00:00:00Z' },
    };
  }

  answer = async (input, init) => {
    await settle(5);
    const url = new URL(input);
    const json = (body, status = 200) =>
      new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } });
    if (url.pathname === '/auth/v1/token') {
      if (url.searchParams.get('grant_type') === 'refresh_token') this.renewals++;
      return json(this.session());
    }
    const bearer = new Headers(init?.headers).get('Authorization').slice('Bearer '.length);
    if (bearer === 'publishable') return json({ code: '42501', message: 'permission denied' }, 401);
    if (this.refusal) return json(this.refusal, 401);
    const { exp } = JSON.parse(Buffer.from(bearer.split('.')[1], 'base64url').toString());
    if (exp <= this.now) {
      this.refused++;
      return json({ code: 'PGRST303', message: 'JWT expired', details: null, hint: null }, 401);
    }
    this.reads++;
    return json([{ user_id: 'u1', display_name: 'Ada', country_code: 'NG', created_at: '2026-12-01T00:00:00Z' }]);
  };
}

function site(t, aheadHours) {
  const project = new Project(aheadHours);
  t.mock.method(globalThis, 'fetch', project.answer);
  process.env.NEXT_PUBLIC_SUPABASE_URL = 'https://project.supabase.co';
  process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY = 'publishable';
  const gateway = SupabaseGateway.fromEnv();
  const auth = new SupabaseAuthRepository(gateway);
  const states = [];
  const stop = auth.authStateChanges((state) => states.push(state));
  t.after(async () => {
    stop();
    await gateway.auth.stopAutoRefresh();
  });
  const name = async () => (await gateway.selectSingle('profiles', 'display_name', 'user_id', 'u1'))?.display_name;
  return { project, gateway, auth, states, name };
}

for (const hours of [1, 2, 26]) {
  test(`${hours} h ahead: a new sign-in is used, not renewed for ever`, async (t) => {
    const { project, auth, states, name } = site(t, hours);

    await auth.signInWithPassword('a@b.co', 'secret');
    await settle();
    assert.equal(await name(), 'Ada');
    await settle();

    assert.equal(project.renewals, 0);
    assert.equal(project.refused, 0);
    assert.equal(states.at(-1).status, 'signed_in');
  });
}

test('the clock is put right afterwards: one renewal, and nobody sees a refusal', async (t) => {
  const { project, auth, gateway, name } = site(t, 2);
  await auth.signInWithPassword('a@b.co', 'secret');
  await settle();

  // An hour and ten minutes later, by the project, with the clock no longer ahead: the token has run
  // out, and this device still gives it time.
  project.aheadMs = -(HOUR + 10 * 60_000);
  assert.deepEqual(await Promise.all([name(), name(), name()]), ['Ada', 'Ada', 'Ada']);

  assert.equal(project.refused, 3);
  assert.equal(project.renewals, 1);
  assert.equal(await name(), 'Ada');
  assert.equal(project.refused, 3);
  assert.equal((await gateway.auth.getSession()).data.session.user.id, 'u1');
});

test('a right clock: nothing is renewed, and the session ends when the server says', async (t) => {
  const { project, auth, gateway, name } = site(t, 0);
  await auth.signInWithPassword('a@b.co', 'secret');
  await settle();
  await name();

  const { session } = (await gateway.auth.getSession()).data;
  const { exp } = JSON.parse(Buffer.from(session.access_token.split('.')[1], 'base64url').toString());
  assert.ok(Math.abs(session.expires_at - exp) <= 1);
  assert.equal(project.renewals, 0);
  assert.equal(project.refused, 0);
});

test('refused for another reason, it is not renewed: that could go on for ever', async (t) => {
  const { project, auth, name } = site(t, 0);
  await auth.signInWithPassword('a@b.co', 'secret');
  await settle();
  project.refusal = { code: 'PGRST301', message: 'JWSError JWSInvalidSignature' };

  await assert.rejects(name(), { code: 'ERR_UNAUTHENTICATED' });
  await settle();
  assert.equal(project.renewals, 0);
});

test('a visitor refused for want of a sign-in is not signed in again', async (t) => {
  const { project, name } = site(t, 0);
  await assert.rejects(name(), { code: 'ERR_UNAUTHENTICATED' });
  assert.equal(project.renewals, 0);
});
