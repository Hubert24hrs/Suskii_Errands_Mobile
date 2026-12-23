// "Report or block" on an errand (B15, 2026-12-22): whom it is about, what is sent, and what a
// block stops. It stops messages, offers and matching; the errand itself goes on.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { beforeEach, test } from 'node:test';

import './support/site.mjs';

const { blockedWith, otherSideOf } = await import('../src/lib/jobPeople.ts');
const { SupabaseGateway } = await import('../src/lib/supabase/gateway.ts');
const { SupabaseSafetyRepository } = await import('../src/lib/supabase/safetyRepository.ts');
const { createMockDatabase } = await import('../src/mocks/fixtures.ts');
const { mockBehavior } = await import('../src/mocks/behavior.ts');
const { MockChatRepository, MockSafetyRepository } = await import('../src/mocks/repos/jobs.ts');
const { MockProviderJobRepository, MockProviderRepository } = await import('../src/mocks/repos/provider.ts');
const { ERRAND_REPORT_REASONS } = await import('../src/mocks/types.ts');
const { default: en } = await import('../src/lib/i18n/en.ts');

beforeEach(() => {
  mockBehavior.latencyMs = 0;
  mockBehavior.currentUserId = 'user-ada';
});

test('the other side is somebody only once there is a provider', () => {
  const own = { customerId: 'customer', providerId: 'ada', workerId: 'ada' };
  assert.equal(otherSideOf({ customerId: 'customer' }, 'customer'), undefined);
  assert.deepEqual(otherSideOf(own, 'customer'), { personId: 'ada', accountId: 'ada' });
  assert.deepEqual(otherSideOf(own, 'ada'), { personId: 'customer', accountId: 'customer' });
  assert.equal(otherSideOf(own, 'stranger'), undefined);
  assert.equal(otherSideOf(own, undefined), undefined);
});

test('a customer deals with the worker, and the business holds the job', () => {
  const sent = { customerId: 'customer', providerId: 'business', workerId: 'worker' };
  assert.deepEqual(otherSideOf(sent, 'customer'), { personId: 'worker', accountId: 'business' });
  for (const runner of ['business', 'worker']) {
    assert.deepEqual(otherSideOf(sent, runner), { personId: 'customer', accountId: 'customer' });
  }
});

test("a worker's block that stops half way reads as not done, and the retry does both", async () => {
  mockBehavior.currentUserId = 'user-chidi';
  const db = createMockDatabase();
  const safety = new MockSafetyRepository(db, mockBehavior);
  const other = otherSideOf(db.requests['job-w1'], 'user-chidi');
  assert.deepEqual(other, { personId: 'provider-musa', accountId: 'provider-swift' });
  let calls = 0;
  const block = async () => {
    for (const id of blockedWith(other)) {
      if (++calls === 2) throw new Error('no answer');
      await safety.blockUser(id, 'harassment');
    }
  };
  await assert.rejects(block());
  // What the page goes by. True here, and the switch was gone while the worker was not blocked.
  assert.equal(await safety.hasBlocked(other.accountId), false);
  await block();
  assert.equal(await safety.hasBlocked(other.personId), true);
  assert.equal(await safety.hasBlocked(other.accountId), true);
  // Somebody who came themselves is one block.
  assert.deepEqual(blockedWith({ personId: 'ada', accountId: 'ada' }), ['ada']);
});

test('a report names the person and the errand; a block and its end name the person', async () => {
  const asked = [];
  const reads = [];
  const gateway = new SupabaseGateway({});
  gateway.rpc = async (name, args) => void asked.push([name, args]);
  gateway.currentAuthUserId = async () => 'me';
  gateway.selectList = async (table, columns, options) => (reads.push([table, columns, options]), [{ blocked_id: 'other' }]);
  const safety = new SupabaseSafetyRepository(gateway);
  await safety.reportUser({ userId: 'other', requestId: 'job-1', reason: 'hate', idempotencyKey: 'key-1' });
  await safety.blockUser('other', 'hate');
  await safety.unblockUser('other');
  assert.deepEqual(asked, [
    [
      'report_user',
      {
        p_idempotency_key: 'key-1',
        p_reason_code: 'hate',
        p_subject_user_id: 'other',
        p_request_id: 'job-1',
        p_details: undefined,
      },
    ],
    ['block_user', { p_user_id: 'other', p_reason_code: 'hate' }],
    ['unblock_user', { p_user_id: 'other' }],
  ]);
  assert.equal(await safety.hasBlocked('other'), true);
  // Staff may read other people's blocks, so the blocker is named too.
  assert.deepEqual(reads, [
    ['blocks', 'blocked_id', { column: 'blocker_id', value: 'me', inColumn: 'blocked_id', inValues: ['other'], limit: 1 }],
  ]);
  gateway.currentAuthUserId = async () => null;
  assert.equal(await safety.hasBlocked('other'), false);
});

test('a block stops messages both ways and offers, and the errand goes on', async () => {
  const db = createMockDatabase();
  const safety = new MockSafetyRepository(db, mockBehavior);
  const chat = new MockChatRepository(db, mockBehavior);
  const jobs = new MockProviderJobRepository(db, mockBehavior);
  const provider = new MockProviderRepository(db, mockBehavior);
  const say = (idempotencyKey) => chat.sendMessage({ jobId: 'job-p1', type: 'text', text: 'Hello', idempotencyKey });
  const feed = () => {
    let requests = [];
    provider.watchNearbyRequests((r) => (requests = r))();
    return requests.map((r) => r.id);
  };
  // Ada does this job for Chidi, who also has a request in her feed.
  await say('rob-1');
  assert.ok(feed().includes('req-feed-3'));
  await safety.blockUser('user-chidi');
  await safety.blockUser('user-chidi');
  assert.equal(await safety.hasBlocked('user-chidi'), true);
  await assert.rejects(say('rob-2'), { code: 'ERR_BLOCKED' });
  assert.ok(!feed().includes('req-feed-3'));
  await assert.rejects(
    provider.submitOffer({
      requestId: 'req-feed-3',
      amount: { amountMinor: 500000, currency: 'NGN' },
      idempotencyKey: 'rob-3',
    }),
    { code: 'ERR_BLOCKED' },
  );
  assert.equal((await jobs.requestStatusChange('job-p1', 'en_route', { idempotencyKey: 'rob-4' })).status, 'en_route');
  // The other side is refused too, and is not told that it was blocked.
  mockBehavior.currentUserId = 'user-chidi';
  assert.equal(await safety.hasBlocked('user-ada'), false);
  await assert.rejects(say('rob-5'), { code: 'ERR_BLOCKED' });
  mockBehavior.currentUserId = 'user-ada';
  await safety.unblockUser('user-chidi');
  await say('rob-6');
});

test('a retried report is the same report', async () => {
  const db = createMockDatabase();
  const safety = new MockSafetyRepository(db, mockBehavior);
  const report = { userId: 'user-chidi', requestId: 'job-p1', reason: 'harassment', idempotencyKey: 'rob-7' };
  await safety.reportUser({ ...report, details: 'Shouted at me' });
  await safety.reportUser({ ...report, details: 'Shouted at me' });
  assert.deepEqual(db.userReports, [
    { userId: 'user-chidi', requestId: 'job-p1', reason: 'harassment', details: 'Shouted at me', reporterId: 'user-ada' },
  ]);
});

test('every reason has words of its own for an errand', () => {
  assert.deepEqual(Object.keys(en.report.errandReasons).sort(), [...ERRAND_REPORT_REASONS].sort());
});
