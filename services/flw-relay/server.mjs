// Flutterwave relay (ADR-0039). Flutterwave accepts Transfer API calls only from whitelisted IP
// addresses, in test mode too, and Supabase Edge Functions have no fixed outbound address. This
// service runs on Cloud Run behind Cloud NAT with one reserved IP, and forwards the few calls that
// need the whitelist. It holds no Flutterwave key: the caller's Authorization header is passed
// through per request. It refuses anybody without the shared secret, forwards only the paths
// below, and logs no bodies or headers (a transfer carries an account number).
import { createServer } from 'node:http';
import { timingSafeEqual } from 'node:crypto';

const UPSTREAM = process.env.FLW_UPSTREAM ?? 'https://api.flutterwave.com';
const MAX_BODY = 64 * 1024;
const TIMEOUT_MS = 20_000;

/** The only calls forwarded: the ones Flutterwave checks against the whitelist. */
export function allowed(method, path) {
  if (method === 'POST' && (path === '/v3/transfers' || path === '/v3/accounts/resolve')) return true;
  if (method === 'POST' && /^\/v3\/transactions\/[0-9]{1,20}\/refund$/.test(path)) return true;
  return method === 'GET' && /^\/v3\/transfers\/[A-Za-z0-9_-]+$/.test(path);
}

export function secretMatches(given, expected) {
  if (typeof given !== 'string' || !expected) return false;
  const a = Buffer.from(given);
  const b = Buffer.from(expected);
  return a.length === b.length && timingSafeEqual(a, b);
}

function send(res, status, body) {
  res.writeHead(status, { 'content-type': 'application/json', 'cache-control': 'no-store' });
  res.end(JSON.stringify(body));
}

async function readBody(req) {
  const chunks = [];
  let size = 0;
  for await (const chunk of req) {
    size += chunk.length;
    if (size > MAX_BODY) throw new Error('too_large');
    chunks.push(chunk);
  }
  return Buffer.concat(chunks);
}

export function handler({ secret, fetchImpl = fetch, upstream = UPSTREAM }) {
  return async (req, res) => {
    const url = new URL(req.url ?? '/', 'http://relay');
    if (req.method === 'GET' && url.pathname === '/healthz') return send(res, 200, { ok: true });
    if (!secretMatches(req.headers['x-relay-secret'], secret)) return send(res, 401, { status: 'error', message: 'relay_unauthorised' });
    if (!allowed(req.method, url.pathname) || url.search) return send(res, 404, { status: 'error', message: 'relay_path_not_allowed' });
    const auth = req.headers.authorization;
    if (typeof auth !== 'string' || !auth.startsWith('Bearer ')) return send(res, 400, { status: 'error', message: 'relay_missing_key' });
    let body;
    try {
      body = req.method === 'POST' ? await readBody(req) : undefined;
    } catch {
      return send(res, 413, { status: 'error', message: 'relay_body_too_large' });
    }
    let upstreamRes;
    try {
      upstreamRes = await fetchImpl(`${upstream}${url.pathname}`, {
        method: req.method,
        headers: { authorization: auth, 'content-type': 'application/json', accept: 'application/json' },
        body,
        signal: AbortSignal.timeout(TIMEOUT_MS),
      });
    } catch (error) {
      // The adapter maps a 5xx without a Flutterwave envelope to "unreachable"; say only which.
      const timeout = error?.name === 'TimeoutError';
      console.log(JSON.stringify({ severity: 'WARNING', event: 'upstream_failed', timeout, path: url.pathname.replace(/\/[^/]+$/, '/:id') }));
      return send(res, 502, { status: 'error', message: timeout ? 'relay_upstream_timeout' : 'relay_upstream_unreachable' });
    }
    const text = await upstreamRes.text();
    console.log(JSON.stringify({ severity: 'INFO', event: 'forwarded', method: req.method, status: upstreamRes.status, path: url.pathname.startsWith('/v3/transfers/') ? '/v3/transfers/:id' : url.pathname.startsWith('/v3/transactions/') ? '/v3/transactions/:id/refund' : url.pathname }));
    res.writeHead(upstreamRes.status, { 'content-type': 'application/json', 'cache-control': 'no-store' });
    res.end(text);
  };
}

if (import.meta.url === `file://${process.argv[1]}` || process.env.RELAY_MAIN === '1') {
  const secret = process.env.RELAY_SECRET;
  if (!secret || secret.length < 32) {
    console.error('RELAY_SECRET must be set (32 characters or more)');
    process.exit(1);
  }
  const port = Number(process.env.PORT ?? 8080);
  createServer(handler({ secret })).listen(port, () => console.log(JSON.stringify({ severity: 'INFO', event: 'listening', port })));
}
