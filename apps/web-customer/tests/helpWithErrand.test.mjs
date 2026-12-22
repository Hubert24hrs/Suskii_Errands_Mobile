// "Get help with this errand" (2026-12-22): the ticket names the errand, for the customer and for
// whoever does it, and the server takes one only from them.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { beforeEach, test } from 'node:test';

import './support/site.mjs';

const { isOnErrand } = await import('../src/lib/jobPeople.ts');
const { SupabaseGateway } = await import('../src/lib/supabase/gateway.ts');
const { SupabaseSupportRepository } = await import('../src/lib/supabase/supportRepository.ts');
const { createMockDatabase } = await import('../src/mocks/fixtures.ts');
const { mockBehavior } = await import('../src/mocks/behavior.ts');
const { MockSupportRepository } = await import('../src/mocks/repos/account.ts');

beforeEach(() => {
  mockBehavior.latencyMs = 0;
  mockBehavior.currentUserId = 'user-ada';
});

test('an errand has its customer, the provider who took it and the worker they sent', () => {
  const job = { customerId: 'customer', providerId: 'business', workerId: 'worker' };
  for (const person of ['customer', 'business', 'worker']) assert.equal(isOnErrand(job, person), true);
  assert.equal(isOnErrand(job, 'colleague'), false);
  assert.equal(isOnErrand({ customerId: 'customer' }, undefined), false);
});

test('a ticket names its errand to the server, and the list knows it again', async () => {
  const asked = [];
  const row = (id, request) => ({
    id,
    request_id: request,
    category: 'Errand: Shopping',
    status: 'open',
    created_at: '2026-12-22T10:00:00Z',
    updated_at: '2026-12-22T10:00:00Z',
  });
  const gateway = new SupabaseGateway({});
  gateway.rpc = async (name, args) => (asked.push([name, args]), 'ticket-1');
  gateway.currentAuthUserId = async () => 'me';
  gateway.selectSingle = async () => row('ticket-1', 'job-1');
  gateway.selectList = async (table) => (table === 'support_tickets' ? [row('ticket-1', 'job-1'), row('ticket-2', null)] : []);
  const support = new SupabaseSupportRepository(gateway);

  const words = { subject: 'Errand: Shopping', body: 'Nobody came.' };
  const ticket = await support.createTicket({ ...words, jobId: 'job-1', idempotencyKey: 'key-1' });
  assert.equal(ticket.jobId, 'job-1');
  await support.createTicket({ ...words, idempotencyKey: 'key-2' });
  assert.deepEqual(
    asked.map(([name, args]) => [name, args.p_request_id]),
    [
      ['open_ticket', 'job-1'],
      ['open_ticket', undefined],
    ],
  );
  assert.deepEqual(
    (await support.getTickets()).map((t) => t.jobId),
    ['job-1', undefined],
  );
});

test("nobody opens a ticket about somebody else's errand", async () => {
  const db = createMockDatabase();
  const support = new MockSupportRepository(db, mockBehavior);
  const words = { subject: 'Errand', body: 'Nobody came.' };
  const own = Object.values(db.requests).find((r) => r.customerId === 'user-ada');
  assert.equal((await support.createTicket({ ...words, jobId: own.id, idempotencyKey: 'key-1' })).jobId, own.id);
  mockBehavior.currentUserId = 'user-chidi';
  await assert.rejects(support.createTicket({ ...words, jobId: own.id, idempotencyKey: 'key-2' }), {
    code: 'ERR_JOB_NOT_FOUND',
  });
});
