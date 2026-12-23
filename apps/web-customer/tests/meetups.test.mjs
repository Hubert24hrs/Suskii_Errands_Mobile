// Reporting a meet-up and blocking its host, one our team took down, and the plan a deleted Meet
// profile leaves behind (M2, M3 and M5, 2026-12-22).
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { beforeEach, test } from 'node:test';

import './support/site.mjs';

const { SupabaseGateway } = await import('../src/lib/supabase/gateway.ts');
const { SupabaseMeetupRepository, meetupFromRow } = await import('../src/lib/supabase/meetupRepository.ts');
const { SupabaseMeetSubscriptionRepository } = await import('../src/lib/supabase/meetV5Repositories.ts');
const { createMockDatabase } = await import('../src/mocks/fixtures.ts');
const { mockBehavior } = await import('../src/mocks/behavior.ts');
const { MockMeetupRepository } = await import('../src/mocks/repos/meet.ts');
const { MEETUP_REPORT_REASONS } = await import('../src/mocks/types.ts');
const { default: en } = await import('../src/lib/i18n/en.ts');

beforeEach(() => {
  mockBehavior.latencyMs = 0;
  mockBehavior.currentUserId = 'user-ada';
});

const meetups = () => new MockMeetupRepository(createMockDatabase(), mockBehavior);
const ids = (list) => list.map((m) => m.id);
const as = async (user, read) => {
  mockBehavior.currentUserId = user;
  try {
    return await read();
  } finally {
    mockBehavior.currentUserId = 'user-ada';
  }
};

test('a report names the meet-up, the reason and whether to block its host', async () => {
  const asked = [];
  const gateway = new SupabaseGateway({});
  gateway.rpc = async (name, args) => {
    asked.push([name, args]);
    return { report_id: 'report-1', blocked: args.p_block };
  };
  const repository = new SupabaseMeetupRepository(gateway);
  assert.equal(
    await repository.reportMeetup('meet-1', { reason: 'spam', details: 'Same text everywhere', block: true }, 'key-1'),
    true,
  );
  assert.equal(await repository.reportMeetup('meet-1', { reason: 'other', block: false }, 'key-2'), false);
  assert.deepEqual(asked, [
    [
      'report_meetup',
      {
        p_idempotency_key: 'key-1',
        p_meetup_id: 'meet-1',
        p_reason_code: 'spam',
        p_details: 'Same text everywhere',
        p_block: true,
      },
    ],
    [
      'report_meetup',
      {
        p_idempotency_key: 'key-2',
        p_meetup_id: 'meet-1',
        p_reason_code: 'other',
        p_details: undefined,
        p_block: false,
      },
    ],
  ]);
});

test('every reason has words', () => {
  assert.deepEqual(MEETUP_REPORT_REASONS.filter((reason) => !en.report.reasons[reason]), []);
  // A code the site does not offer would be a report nobody can make.
  assert.equal(MEETUP_REPORT_REASONS.length, Object.keys(en.report.reasons).length);
});

test('one our team took down comes as cancelled, without its words or its host', async () => {
  const row = meetupFromRow({
    id: 'meet-4',
    title: 'Quick money evening',
    description: null,
    host_first_name: null,
    status: 'cancelled',
    venue_name: 'Obalende bus stop',
    venue_lat: 6.44,
    venue_lng: 3.41,
    is_attending: true,
  });
  assert.deepEqual([row.status, row.description, row.hostFirstName, row.isAttending], ['cancelled', '', '', true]);

  // The mock keeps the same rule: only the people going still see it, nobody else can.
  const repository = meetups();
  const mine = await repository.getMeetup('meet-4');
  assert.deepEqual([mine.status, mine.description, mine.hostFirstName, mine.isAttending], ['cancelled', '', '', true]);
  assert.ok(ids(await repository.myMeetups()).includes('meet-4'));
  assert.ok(!ids(await repository.listMeetups()).includes('meet-4'));
  await as('user-bisi', () => assert.rejects(repository.getMeetup('meet-4'), { code: 'ERR_MEETUP_NOT_FOUND' }));
  await as('user-chidi', () => assert.rejects(repository.getMeetup('meet-4'), { code: 'ERR_MEETUP_NOT_FOUND' }));
});

test('blocking a host takes all their meet-ups away, and both of you out of the other one', async () => {
  const repository = meetups();
  await repository.joinMeetup('meet-3', 'join-1');
  assert.equal(await repository.reportMeetup('meet-1', { reason: 'harassment', block: true }, 'block-1'), true);
  assert.deepEqual(ids(await repository.listMeetups()), ['meet-2']);
  assert.deepEqual(ids(await repository.myMeetups()), ['meet-2']);
  await assert.rejects(repository.getMeetup('meet-1'), { code: 'ERR_MEETUP_NOT_FOUND' });
  // The same block, from the other side; and her place at his other meet-up is free again.
  await as('user-chidi', async () => {
    assert.deepEqual(ids(await repository.listMeetups()), ['meet-1', 'meet-3']);
    assert.deepEqual((await repository.attendees('meet-3')).map((a) => a.isHost), [true]);
  });
  // An answer that was lost: the same report again gives the same answer, though the meet-up is gone.
  assert.equal(await repository.reportMeetup('meet-1', { reason: 'harassment', block: true }, 'block-1'), true);
});

test('a report without a block leaves the meet-up where it was', async () => {
  const repository = meetups();
  assert.equal(await repository.reportMeetup('meet-1', { reason: 'spam', block: false }, 'report-1'), false);
  assert.ok(ids(await repository.listMeetups()).includes('meet-1'));
  await assert.rejects(
    repository.reportMeetup('meet-1', { reason: 'spam', details: 'More to say', block: false }, 'report-1'),
    { code: 'ERR_IDEMPOTENCY_KEY_REUSED' },
  );
});

test('nobody reports their own meet-up, or more than twenty in a day', async () => {
  const repository = meetups();
  await assert.rejects(repository.reportMeetup('meet-2', { reason: 'spam', block: false }, 'own'), {
    code: 'ERR_INVALID_ARGUMENT',
  });
  for (let i = 0; i < 20; i++) await repository.reportMeetup('meet-1', { reason: 'spam', block: false }, `many-${i}`);
  await assert.rejects(repository.reportMeetup('meet-1', { reason: 'spam', block: false }, 'one-more'), {
    code: 'ERR_RATE_LIMITED',
  });
  assert.match(en.report.tooMany, /tomorrow/);
});

test('a Meet plan is mentioned while its store goes on charging', async () => {
  const gateway = new SupabaseGateway({});
  const repository = new SupabaseMeetSubscriptionRepository(gateway);
  const plans = async (...subscriptions) => {
    gateway.rpc = async (name) => (assert.equal(name, 'my_meet_entitlements'), { subscriptions });
    return repository.getMyEntitlements();
  };
  assert.deepEqual(await plans(), {});
  assert.deepEqual(await plans({ store: 'play_store', active: true, will_renew: false }), {});
  assert.deepEqual(await plans({ store: 'app_store', active: true, will_renew: true }), {
    renewing: { store: 'app_store' },
  });
  // Not known whether it renews: an active one may.
  assert.deepEqual(await plans({ store: 'play_store', active: true, will_renew: null }), {
    renewing: { store: 'play_store' },
  });
  assert.deepEqual(await plans({ store: 'play_store', active: false, will_renew: null }), {});
});
