import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { allowed, handler, secretMatches } from './server.mjs';

const SECRET = 'a'.repeat(40);

async function withRelay(fetchImpl, fn) {
  const server = createServer(handler({ secret: SECRET, fetchImpl, upstream: 'https://flw.example' }));
  await new Promise((r) => server.listen(0, r));
  const base = `http://127.0.0.1:${server.address().port}`;
  try {
    await fn(base);
  } finally {
    server.close();
  }
}

test('only the whitelisted Flutterwave calls are allowed', () => {
  assert.equal(allowed('POST', '/v3/transfers'), true);
  assert.equal(allowed('GET', '/v3/transfers/1933'), true);
  assert.equal(allowed('POST', '/v3/accounts/resolve'), true);
  assert.equal(allowed('POST', '/v3/transactions/285959875/refund'), true);
  assert.equal(allowed('GET', '/v3/transactions/285959875/refund'), false);
  assert.equal(allowed('POST', '/v3/transactions/1/verify'), false);
  assert.equal(allowed('POST', '/v3/transactions/../balances/refund'), false);
  assert.equal(allowed('POST', '/v3/payments'), false);
  assert.equal(allowed('GET', '/v3/transfers'), false);
  assert.equal(allowed('GET', '/v3/transfers/1/../../balances'), false);
  assert.equal(allowed('DELETE', '/v3/transfers/1'), false);
});

test('the secret is compared exactly', () => {
  assert.equal(secretMatches(SECRET, SECRET), true);
  assert.equal(secretMatches('a'.repeat(39), SECRET), false);
  assert.equal(secretMatches(undefined, SECRET), false);
  assert.equal(secretMatches(SECRET, ''), false);
});

test('a caller without the secret gets nothing forwarded', async () => {
  let called = false;
  await withRelay(() => { called = true; }, async (base) => {
    const r = await fetch(`${base}/v3/transfers`, { method: 'POST', headers: { authorization: 'Bearer k' }, body: '{}' });
    assert.equal(r.status, 401);
  });
  assert.equal(called, false);
});

test('a transfer is forwarded with the caller key, and the answer comes back as it was', async () => {
  const seen = [];
  const fake = async (url, init) => {
    seen.push({ url, method: init.method, auth: init.headers.authorization, body: init.body?.toString() });
    return new Response(JSON.stringify({ status: 'success', data: { id: 7, status: 'NEW' } }), { status: 200 });
  };
  await withRelay(fake, async (base) => {
    const r = await fetch(`${base}/v3/transfers`, {
      method: 'POST',
      headers: { authorization: 'Bearer FLWSECK_TEST-x', 'x-relay-secret': SECRET, 'content-type': 'application/json' },
      body: JSON.stringify({ amount: 4500 }),
    });
    assert.equal(r.status, 200);
    assert.deepEqual(await r.json(), { status: 'success', data: { id: 7, status: 'NEW' } });
  });
  assert.deepEqual(seen, [{ url: 'https://flw.example/v3/transfers', method: 'POST', auth: 'Bearer FLWSECK_TEST-x', body: '{"amount":4500}' }]);
});

test('any other path is refused even with the secret', async () => {
  await withRelay(async () => new Response('{}'), async (base) => {
    const r = await fetch(`${base}/v3/balances`, { headers: { authorization: 'Bearer k', 'x-relay-secret': SECRET } });
    assert.equal(r.status, 404);
    const q = await fetch(`${base}/v3/transfers/7?x=1`, { headers: { authorization: 'Bearer k', 'x-relay-secret': SECRET } });
    assert.equal(q.status, 404);
  });
});
