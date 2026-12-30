// A sign-in on a device whose clock is wrong: the website's own client, sign-in and supabase-js,
// against a project that answers by its own clock.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/site.mjs';

const { SupabaseGateway } = await import('../src/lib/supabase/gateway.ts');
const { SupabaseAuthRepository } = await import('../src/lib/supabase/authRepository.ts');

const MINUTE = 60_000;
const HOUR = 60 * MINUTE;
const part = (value) => Buffer.from(JSON.stringify(value)).toString('base64url');
const claims = (token) => JSON.parse(Buffer.from(token.split('.')[1], 'base64url').toString());
const settle = (ms = 100) => new Promise((done) => setTimeout(done, ms));

/** The project, the time by its clock, and the clock of the device the site is open on. */
class World {
  renewals = 0;
  refused = 0;
  photos = 0;
  /** How a renewal is refused, once the session is ended from elsewhere. */
  ended = undefined;
  /** A refusal of the data service for another reason than the time. */
  refusal = undefined;
  #serial = 0;
  #now = Date.UTC(2026, 11, 27, 12);
  #asleep = 0;

  constructor(t, ahead) {
    this.timers = t.mock.timers;
    this.timers.enable({ apis: ['Date'] });
    this.later(0, ahead);
    t.mock.method(performance, 'now', () => this.#now - this.#asleep);
    t.mock.method(globalThis, 'fetch', this.answer);
  }

  /** The computer sleeps, and the browser's running time stands still. */
  sleep(ms, ahead = this.ahead) {
    this.#asleep += ms;
    this.later(ms, ahead);
  }

  /** Time passes, and the device's clock is `ahead` by then. */
  later(ms, ahead = this.ahead) {
    this.#now += ms;
    this.ahead = ahead;
    this.timers.setTime(this.#now + ahead);
  }

  get now() {
    return Math.floor(this.#now / 1000);
  }

  session() {
    const serial = ++this.#serial;
    const end = this.now + 3600;
    return {
      access_token: `${part({ alg: 'HS256', typ: 'JWT' })}.${part({ sub: 'u1', exp: end, name: 'Adé' })}.signature${serial}`,
      token_type: 'bearer',
      expires_in: 3600,
      expires_at: end,
      refresh_token: `refresh-${serial}`,
      user: { id: 'u1', aud: 'authenticated', app_metadata: {}, user_metadata: {}, created_at: '2026-12-01T00:00:00Z' },
    };
  }

  /** Only the data service's answers carry a date that a browser may read. */
  answer = async (input, init) => {
    const { pathname, searchParams } = new URL(input);
    const reply = (body, status = 200, headers = {}) => new Response(JSON.stringify(body), { status, headers });
    const now = this.now;
    await settle(5);
    if (pathname === '/auth/v1/user') return reply(this.session().user);
    if (pathname === '/auth/v1/token') {
      if (searchParams.get('grant_type') === 'refresh_token') {
        this.renewals++;
        if (this.ended) return reply({ error_code: 'refresh_token_not_found', msg: 'Invalid Refresh Token' }, this.ended);
      }
      return reply(this.session());
    }

    const bearer = new Headers(init?.headers).get('Authorization').slice('Bearer '.length);
    const runOut = bearer !== 'publishable' && claims(bearer).exp <= now;
    if (runOut) this.refused++;
    if (pathname.startsWith('/storage/v1/')) {
      if (runOut) return reply({ statusCode: '403', error: 'Unauthorized', message: '"exp" claim timestamp check failed' }, 400);
      this.photos++;
      return reply({ Key: 'kyc-docs/u1/id.jpg', Id: '1' });
    }
    const date = { date: new Date(now * 1000).toUTCString() };
    if (bearer === 'publishable') return reply({ code: '42501', message: 'permission denied' }, 401, date);
    if (this.refusal) return reply(this.refusal, 401, date);
    if (runOut) return reply({ code: 'PGRST303', message: 'JWT expired', details: null, hint: null }, 401, date);
    return reply([{ user_id: 'u1', display_name: 'Ada', country_code: 'NG', created_at: '2026-12-01T00:00:00Z' }], 200, date);
  };
}

/** The storage of a browser, which all its tabs share. */
function browser(t, storage) {
  const kept = new Map();
  globalThis.window = {
    location: { search: '' },
    localStorage: storage ?? {
      getItem: (key) => kept.get(key) ?? null,
      setItem: (key, value) => void kept.set(key, value),
      removeItem: (key) => void kept.delete(key),
    },
  };
  t.after(() => delete globalThis.window);
  return kept;
}

/** The site, opened in one tab of the browser. */
function open(t) {
  process.env.NEXT_PUBLIC_SUPABASE_URL = 'https://project.supabase.co';
  process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY = 'publishable';
  const gateway = SupabaseGateway.fromEnv();
  const auth = new SupabaseAuthRepository(gateway);
  const states = [];
  const stop = auth.authStateChanges((state) => states.push(state.status));
  t.after(async () => {
    stop();
    await gateway.auth.stopAutoRefresh();
  });
  return {
    states,
    session: async () => (await gateway.auth.getSession()).data.session,
    signIn: async () => {
      await auth.signInWithPassword('a@b.co', 'secret');
      await settle();
    },
    changePassword: async () => assert.equal((await gateway.auth.updateUser({ password: 'secret2' })).error, null),
    name: async () => (await gateway.selectSingle('profiles', 'display_name', 'user_id', 'u1'))?.display_name,
    sendPhoto: () => gateway.uploadBinary('kyc-docs', 'u1/id.jpg', new Blob(['photo']), 'image/jpeg'),
  };
}

for (const hours of [1, 2, 26, -2]) {
  test(`a clock ${hours} h ahead: a sign-in is used until its end, and then renewed once`, async (t) => {
    const world = new World(t, hours * HOUR);
    browser(t);
    const site = open(t);

    await site.signIn();
    assert.equal(await site.name(), 'Ada');
    world.later(50 * MINUTE);
    assert.equal(await site.name(), 'Ada');
    assert.equal(world.renewals, 0);

    world.later(15 * MINUTE);
    assert.equal(await site.name(), 'Ada');
    assert.equal(await site.name(), 'Ada');
    assert.equal(world.renewals, 1);
    assert.equal(world.refused, 0);
    assert.equal(site.states.at(-1), 'signed_in');
  });
}

test('supabase-js stores again what it has read, and the end is not moved a second time', async (t) => {
  const world = new World(t, 2 * HOUR);
  browser(t);
  const site = open(t);
  await site.signIn();
  await site.changePassword();

  world.later(65 * MINUTE);
  assert.equal(await site.name(), 'Ada');
  assert.equal(world.renewals, 1);
  assert.equal(world.refused, 0);
});

test('a page opened on a clock that is ahead renews once and goes on with that', async (t) => {
  const world = new World(t, 2 * HOUR);
  browser(t);
  await open(t).signIn();

  const site = open(t);
  assert.deepEqual(await Promise.all([site.name(), site.name(), site.name()]), ['Ada', 'Ada', 'Ada']);
  assert.equal(await site.name(), 'Ada');
  assert.equal(world.renewals, 1);
  assert.equal(world.refused, 0);
});

test('the clock is put right while the page is open: renewed once at the end', async (t) => {
  const world = new World(t, 2 * HOUR);
  browser(t);
  const site = open(t);
  await site.signIn();

  world.later(70 * MINUTE, 0);
  assert.deepEqual(await Promise.all([site.name(), site.name(), site.name()]), ['Ada', 'Ada', 'Ada']);
  assert.equal(await site.name(), 'Ada');
  assert.equal(world.renewals, 1);
  assert.equal(world.refused, 0);
});

test('the clock is put right while the computer sleeps: refused, renewed once, and nobody notices', async (t) => {
  const world = new World(t, 2 * HOUR);
  browser(t);
  const site = open(t);
  await site.signIn();

  world.sleep(70 * MINUTE, 0);
  assert.deepEqual(await Promise.all([site.name(), site.name(), site.name()]), ['Ada', 'Ada', 'Ada']);
  assert.equal(world.refused, 3);
  assert.equal(world.renewals, 1);
  assert.equal(await site.name(), 'Ada');
  assert.equal(world.refused, 3);
});

test('the clock was put right before the page asked for anything: a photo goes with a good token', async (t) => {
  const world = new World(t, 2 * HOUR);
  browser(t);
  const site = open(t);
  await site.signIn();

  world.later(50 * MINUTE, 0);
  await site.name();
  world.later(20 * MINUTE);
  await site.sendPhoto();
  assert.equal(world.photos, 1);
  assert.equal(world.renewals, 1);
  assert.equal(world.refused, 0);
});

// Storage and the Edge Functions say neither the time nor that a token has run out.
test('the clock is put right with the form open: the photo goes with a good token', async (t) => {
  const world = new World(t, 2 * HOUR);
  browser(t);
  const site = open(t);
  await site.signIn();
  world.later(50 * MINUTE);
  await site.name();

  world.later(20 * MINUTE, 0);
  await site.sendPhoto();
  assert.equal(world.photos, 1);
  assert.equal(world.renewals, 1);
  assert.equal(world.refused, 0);
});

test('the computer slept: a photo goes with a good token too', async (t) => {
  const world = new World(t, 2 * HOUR);
  browser(t);
  const site = open(t);
  await site.signIn();

  world.sleep(70 * MINUTE);
  await site.sendPhoto();
  assert.equal(world.photos, 1);
  assert.equal(world.renewals, 1);
  assert.equal(world.refused, 0);
});

for (const status of [400, 401]) {
  test(`a session ended elsewhere, a renewal answered ${status}: it is over here as well`, async (t) => {
    const world = new World(t, 2 * HOUR);
    browser(t);
    const site = open(t);
    await site.signIn();

    world.ended = status;
    world.sleep(70 * MINUTE, 0);
    await assert.rejects(site.name(), { code: 'ERR_UNAUTHENTICATED' });
    await settle();
    assert.equal(await site.session(), null);
    assert.equal(site.states.at(-1), 'signed_out');
  });
}

test('two tabs find the token run out at the same moment, and both go on', async (t) => {
  const world = new World(t, 2 * HOUR);
  browser(t);
  const [one, other] = [open(t), open(t)];
  await one.signIn();
  assert.equal(await other.name(), 'Ada');

  world.sleep(70 * MINUTE, 0);
  assert.deepEqual(await Promise.all([one.name(), other.name(), one.name(), other.name()]), ['Ada', 'Ada', 'Ada', 'Ada']);
});

test('a right clock: nothing is renewed, and the session ends when the server says', async (t) => {
  const world = new World(t, 0);
  const kept = browser(t);
  const site = open(t);
  await site.signIn();
  await site.name();

  const session = await site.session();
  assert.equal(session.expires_at, claims(session.access_token).exp);
  assert.deepEqual([...kept.keys()], ['sb-project-auth-token']);
  assert.equal(world.renewals, 0);
  assert.equal(world.refused, 0);
});

test('a browser that keeps nothing: the sign-in lasts as long as the page', async (t) => {
  new World(t, 0);
  const no = () => {
    throw new Error('The operation is insecure.');
  };
  browser(t, { getItem: no, setItem: no, removeItem: no });
  const site = open(t);
  await site.signIn();
  assert.equal(await site.name(), 'Ada');
});

test('refused for another reason, it is not renewed: that could go on for ever', async (t) => {
  const world = new World(t, 0);
  browser(t);
  const site = open(t);
  await site.signIn();
  world.refusal = { code: 'PGRST301', message: 'JWSError JWSInvalidSignature' };

  await assert.rejects(site.name(), { code: 'ERR_UNAUTHENTICATED' });
  assert.equal(world.renewals, 0);
});

test('a visitor refused for want of a sign-in is not signed in again', async (t) => {
  const world = new World(t, 0);
  browser(t);
  await assert.rejects(open(t).name(), { code: 'ERR_UNAUTHENTICATED' });
  assert.equal(world.renewals, 0);
});
