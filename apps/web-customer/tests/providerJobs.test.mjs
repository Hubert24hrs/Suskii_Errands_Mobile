// The provider's side of the website on Supabase: which jobs are theirs.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/site.mjs';

const { SupabaseGateway } = await import('../src/lib/supabase/gateway.ts');
const { SupabaseProviderRepository } = await import('../src/lib/supabase/providerRepository.ts');

const settle = () => new Promise((resolve) => setImmediate(resolve));

const job = (n, people) => ({
  request_id: `request-${n}`,
  provider_id: 'somebody',
  worker_id: 'somebody',
  created_at: `2026-12-22T09:${String(n % 60).padStart(2, '0')}:00Z`,
  ...people,
});
const request = (n, status) => ({
  id: `request-${n}`,
  customer_id: 'customer-1',
  status,
  urgency: 'standard',
  description: `Errand ${n}`,
  created_at: `2026-12-22T08:${String(n % 60).padStart(2, '0')}:00Z`,
});

/** The server's rows, with the filters a read of them can ask for. */
function site({ jobs, requests }) {
  const reads = [];
  const gateway = new SupabaseGateway({});
  gateway.selectList = async (table, _columns, options = {}) => {
    reads.push([table, options]);
    let rows = { jobs, requests }[table];
    if (options.anyOf) rows = rows.filter((row) => options.anyOf.some((c) => row[c] === options.anyValue));
    if (options.column) rows = rows.filter((row) => row[options.column] === options.value);
    if (options.inColumn) rows = rows.filter((row) => options.inValues.includes(row[options.inColumn]));
    return rows;
  };
  gateway.listen = () => () => {};
  gateway.currentAuthUserId = async () => 'me';
  return { reads, provider: new SupabaseProviderRepository(gateway) };
}

// V4 (2026-12-22): a job a business gave to its worker reached no list of the worker's.
test('a job a business gave me is among my jobs, once, open or finished', async () => {
  const { provider } = site({
    jobs: [
      job(1, { provider_id: 'me', worker_id: 'me' }),
      job(2, { provider_id: 'business', worker_id: 'me' }),
      job(3, { provider_id: 'business', worker_id: 'colleague' }),
      job(4, { provider_id: 'business', worker_id: 'me' }),
    ],
    requests: [request(1, 'assigned'), request(2, 'en_route'), request(3, 'assigned'), request(4, 'closed')],
  });
  const seen = [];
  const leave = provider.watchMyJobs((jobs) => seen.push(jobs.map((j) => j.id)));
  await settle();
  leave();
  assert.deepEqual(seen, [['request-2', 'request-1']]);
  assert.deepEqual((await provider.getMyJobsHistory()).map((j) => j.id), ['request-4']);
});

test('somebody with hundreds of jobs reads them a hundred ids at a time, and no further than it shows', async () => {
  const numbers = Array.from({ length: 250 }, (_, n) => n);
  const { reads, provider } = site({
    jobs: numbers.map((n) => job(n, { provider_id: 'me', worker_id: 'me' })),
    requests: numbers.map((n) => request(n, 'closed')),
  });
  assert.equal((await provider.getMyJobsHistory(120)).length, 120);
  assert.deepEqual(
    reads.filter(([table]) => table === 'requests').map(([, options]) => options.inValues.length),
    [100, 100],
  );
});

test('a read can ask for an id in either of two columns', async () => {
  const asked = [];
  const query = {
    or: (filter) => (asked.push(filter), query),
    order: () => query,
    limit: () => query,
    then: (done) => done({ data: [], error: null }),
  };
  const gateway = new SupabaseGateway({ from: () => ({ select: () => query }) });
  await gateway.selectList('jobs', 'request_id', { anyOf: ['provider_id', 'worker_id'], anyValue: 'me' });
  assert.deepEqual(asked, ['provider_id.eq.me,worker_id.eq.me']);
});
