// The provider's side of the website on Supabase: which jobs are theirs.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/site.mjs';

const { SupabaseGateway } = await import('../src/lib/supabase/gateway.ts');
const { SupabaseProviderRepository, offerRequestFromRow } = await import('../src/lib/supabase/providerRepository.ts');
const { SupabaseRequestRepository } = await import('../src/lib/supabase/requestRepository.ts');
const { createMockDatabase } = await import('../src/mocks/fixtures.ts');
const { mockBehavior } = await import('../src/mocks/behavior.ts');
const { MockDisputeRepository } = await import('../src/mocks/repos/account.ts');
const { MockProviderRepository } = await import('../src/mocks/repos/provider.ts');
const { MockOfferRepository, MockRequestRepository } = await import('../src/mocks/repos/requests.ts');

const settle = () => new Promise((resolve) => setImmediate(resolve));

const job = (n, people) => ({
  request_id: `request-${n}`,
  provider_id: 'somebody',
  worker_id: 'somebody',
  agreed_amount_minor: 100 * n,
  currency: 'NGN',
  assigned_at: '2026-12-22T09:59:00Z',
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

// Unasked, `provider_feed` stops at 5 km and 20 rows, and the alerts go out to 30 km.
test('the list of errands reaches as far as the alerts do', async () => {
  const gateway = new SupabaseGateway({});
  const asked = [];
  gateway.rpc = async (name, args) => (asked.push([name, args]), []);
  gateway.currentAuthUserId = async () => 'me';
  gateway.refreshes = (read) => (void read(), () => {});
  const seen = [];
  const leave = new SupabaseProviderRepository(gateway).watchNearbyRequests((rows) => seen.push(rows));
  await settle();
  leave();
  assert.deepEqual(asked, [['provider_feed', { p_radius_m: 30000, p_limit: 50 }]]);
  assert.deepEqual(seen, [[]]);
});

// 2026-12-22: the server closes an errand to its provider until the customer has paid, and an
// accepted offer led to a page that loaded for ever.
test('a job the customer has not paid for is told apart, and its errand is not asked for', async () => {
  const { reads, provider } = site({
    jobs: [job(1, { provider_id: 'me' }), job(2, { provider_id: 'me', worker_id: null, assigned_at: null })],
    requests: [request(1, 'assigned')],
  });
  const seen = [];
  const leave = provider.watchMyJobs((jobs, unpaid) => seen.push([jobs.map((j) => j.id), unpaid]));
  await settle();
  leave();
  assert.deepEqual(seen, [
    [['request-1'], [{ requestId: 'request-2', agreedPrice: { amountMinor: 200, currency: 'NGN' } }]],
  ]);
  assert.deepEqual(reads.find(([table]) => table === 'requests')[1].inValues, ['request-1']);
});

test('a watched errand says when there is nothing to read', async () => {
  const gateway = new SupabaseGateway({});
  let row = null;
  gateway.selectSingle = async () => row;
  gateway.selectList = async () => [];
  let again;
  gateway.watchRows = (_table, _key, onRows) => ((again = onRows), () => {});
  const seen = [];
  new SupabaseRequestRepository(gateway).watchJob(
    'request-1',
    (j) => seen.push(j.status),
    () => seen.push('nothing'),
  );
  await settle();
  row = request(1, 'assigned');
  again([]);
  await settle();
  assert.deepEqual(seen, ['nothing', 'assigned']);
});

test("an offer's errand comes with what the feed showed, and without words staff took down", () => {
  const row = {
    thread_id: 't-1',
    request_id: 'r-1',
    category_key: 'shopping',
    is_custom_category: false,
    custom_category_label: null,
    description: null,
    urgency: 'urgent',
    pickup_approx_lat: 6.45,
    pickup_approx_lng: 3.47,
    has_destination: true,
    scheduled_at: '2026-12-24T09:00:00Z',
    item_float_minor: 250000,
    currency: 'NGN',
    request_status: 'payment_pending',
  };
  assert.deepEqual(offerRequestFromRow(row), {
    threadId: 't-1',
    requestId: 'r-1',
    categoryId: 'shopping',
    isCustomCategory: false,
    customCategoryLabel: undefined,
    description: undefined,
    urgency: 'urgent',
    status: 'payment_pending',
    hasDestination: true,
    area: { latitude: 6.45, longitude: 3.47 },
    scheduledAt: new Date('2026-12-24T09:00:00Z'),
    itemFloat: { amountMinor: 250000, currency: 'NGN' },
  });
});

test('the mock opens an errand to its provider at the payment, not at the agreement', async () => {
  mockBehavior.latencyMs = 0;
  mockBehavior.currentUserId = 'user-ada';
  const db = createMockDatabase();
  const provider = new MockProviderRepository(db, mockBehavior);
  await new MockOfferRepository(db, mockBehavior).acceptOffer('offer-p1', 'provider-jobs-1');

  const errand = async () => (await provider.getMyOfferRequests()).find((e) => e.requestId === 'req-feed-3');
  assert.equal((await errand()).status, 'agreed');
  // The customer chose somebody else: the service, and closed.
  const chosen = db.requests['req-feed-3'];
  db.requests['req-feed-3'] = { ...chosen, providerId: 'provider-musa' };
  assert.deepEqual(
    (({ categoryId, status, description, area }) => [categoryId, status, description, area])(await errand()),
    [chosen.categoryId, 'closed', undefined, undefined],
  );
  db.requests['req-feed-3'] = chosen;
  let mine;
  provider.watchMyJobs((jobs, unpaid) => (mine = [jobs.map((j) => j.id), unpaid.map((j) => j.requestId)]));
  assert.equal(mine[0].includes('req-feed-3'), false);
  assert.deepEqual(mine[1], ['req-feed-3']);

  const seen = [];
  new MockRequestRepository(db, mockBehavior).watchJob(
    'req-feed-3',
    (j) => seen.push(j.pickup.label),
    () => seen.push('nothing'),
  );
  db.requests['req-feed-3'] = { ...db.requests['req-feed-3'], status: 'paid_held' };
  db.jobEvents.emit(db.requests['req-feed-3']);
  assert.deepEqual(seen, ['nothing', 'Ikoyi']);
  assert.equal(mine[0].includes('req-feed-3'), true);
  assert.deepEqual(mine[1], []);
});

// `private.dispute_summary` of 20261222150200: what a decision left is the business's money.
test('a worker reads a decided dispute without its amounts, the business that sent them reads both', async () => {
  mockBehavior.latencyMs = 0;
  mockBehavior.disputeResolveDelayMs = 0;
  const db = createMockDatabase();
  const disputes = new MockDisputeRepository(db, mockBehavior);
  db.requests['job-w1'] = { ...db.requests['job-w1'], providerId: 'user-ada' };
  mockBehavior.currentUserId = 'user-chidi';
  const { id } = await disputes.openDispute({
    jobId: 'job-w1',
    reasonKey: 'late',
    idempotencyKey: 'provider-jobs-dispute',
  });
  await new Promise((resolve) => setTimeout(resolve, 20));

  const read = async (userId) => {
    mockBehavior.currentUserId = userId;
    const { outcome } = await disputes.getDispute(id);
    return [outcome.resolutionKey, outcome.providerReceived?.amountMinor, outcome.refundOnJob?.amountMinor];
  };
  assert.deepEqual(await read('provider-musa'), ['partial_refund', undefined, undefined]);
  assert.deepEqual(await read('user-ada'), ['partial_refund', 306250, 350000]);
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
