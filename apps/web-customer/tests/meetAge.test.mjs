// Hosting and joining a meet-up need a date of birth once Suskii Meet is on for the account; looking
// at meet-ups asks nobody for one (the owner's round of 2026-12-22, contract item 24). Somebody who
// gave an under-18 date is shown no meet-ups but their own.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { beforeEach, test } from 'node:test';

import './support/site.mjs';

const { SupabaseGateway } = await import('../src/lib/supabase/gateway.ts');
const { SupabaseMeetAccessRepository, meetStateFromWire } = await import(
  '../src/lib/supabase/meetV5Repositories.ts'
);
const { afterMeetAge, ageOn, asksMeetAge, retryMeetup } = await import('../src/lib/meetAge.ts');
const { AppError } = await import('../src/mocks/errors.ts');
const { createMockDatabase } = await import('../src/mocks/fixtures.ts');
const { mockBehavior } = await import('../src/mocks/behavior.ts');
const { MockMeetupRepository } = await import('../src/mocks/repos/meet.ts');
const { MockMeetAccessRepository, meetV5Mock } = await import('../src/mocks/repos/meetV5.ts');

beforeEach(() => {
  mockBehavior.latencyMs = 0;
  mockBehavior.meetOn = true;
  mockBehavior.meetAgeGiven = false;
  meetV5Mock.checkedIn.clear();
});

const refusal = (code) => (error) => error.code === code;
const state = (eligibility) => ({ v5: true, eligibility, suspended: false });

test('an age turns on the birthday, by the date alone', () => {
  const today = new Date(2026, 11, 22, 0, 30);
  assert.equal(ageOn('2008-12-22', today), 18);
  assert.equal(ageOn('2008-12-23', today), 17);
  assert.equal(ageOn('2008-02-29', new Date(2026, 1, 28)), 17);
  assert.equal(ageOn('2008-02-29', new Date(2026, 2, 1)), 18);
  // What is not a birthday: tomorrow, and a year still being typed.
  assert.equal(ageOn('2026-12-23', today), -1);
  assert.ok(ageOn('0002-05-17', today) > 99);
});

test('the date goes to the server as it was chosen, and its answer comes back', async () => {
  const gateway = new SupabaseGateway({});
  const calls = [];
  let answer = { status: 'refused', age: null };
  gateway.rpc = async (name, params) => {
    calls.push([name, params]);
    return answer;
  };
  const access = new SupabaseMeetAccessRepository(gateway);
  assert.equal(await access.checkIn('2009-01-01', 3, 'key-1'), 'refused');
  assert.deepEqual(calls, [
    ['meet_check_in', { p_idempotency_key: 'key-1', p_birth_date: '2009-01-01', p_guidelines_version: 3 }],
  ]);
  answer = { status: 'eligible', age: 31 };
  assert.equal(await access.checkIn('1995-05-17', 3, 'key-2'), 'eligible');
  answer = null;
  assert.equal(await access.checkIn('1995-05-17', 3, 'key-3'), 'unavailable');
});

test('the state carries the page somebody agrees to', () => {
  const url = 'https://example.test/en/legal/meet-guidelines';
  const guidelines = { required_version: 3, accepted_version: null, url };
  assert.deepEqual(meetStateFromWire({ v5: true, eligibility: 'none', guidelines }).guidelines, {
    requiredVersion: 3,
    url,
  });
  assert.equal(meetStateFromWire({ v5: false, eligibility: null, guidelines: null }).guidelines, undefined);
});

test('only an account with Meet on and no date of birth is asked', () => {
  assert.equal(asksMeetAge(undefined), false);
  assert.equal(asksMeetAge({ v5: false, suspended: false }), false);
  assert.equal(asksMeetAge(state('eligible')), false);
  for (const answer of ['none', 'refused', 'unavailable']) assert.equal(asksMeetAge(state(answer)), true);
});

test('what somebody was doing goes on after the question, or not at all', async () => {
  const did = [];
  const ask = (given) => async () => {
    did.push('asked');
    return given;
  };
  const host = async () => {
    did.push('hosted');
    return 'meet-9';
  };
  assert.equal(await afterMeetAge(state('none'), ask(true), host), 'meet-9');
  assert.deepEqual(did.splice(0), ['asked', 'hosted']);
  assert.equal(await afterMeetAge(state('none'), ask(false), host), undefined);
  assert.deepEqual(did.splice(0), ['asked']);
  assert.equal(await afterMeetAge(state('eligible'), ask(true), host), 'meet-9');
  assert.deepEqual(did.splice(0), ['hosted']);
});

test('the server may ask when the page did not know, and only once', async () => {
  const required = new AppError('ERR_MEET_ELIGIBILITY_REQUIRED');
  let asked = 0;
  const ask = async () => {
    asked += 1;
    return true;
  };
  const answers = [required, 'joined'];
  const join = async () => {
    const answer = answers.shift();
    if (typeof answer === 'string') return answer;
    throw answer;
  };
  assert.equal(await afterMeetAge({ v5: false, suspended: false }, ask, join), 'joined');
  assert.equal(asked, 1);
  answers.push(required, required);
  await assert.rejects(afterMeetAge(undefined, ask, join), refusal('ERR_MEET_ELIGIBILITY_REQUIRED'));
  assert.equal(asked, 2);
  answers.push(new AppError('ERR_MEETUP_FULL'));
  await assert.rejects(afterMeetAge(undefined, ask, join), refusal('ERR_MEETUP_FULL'));
  assert.equal(asked, 2);
});

test('a closed or missing meet-up is an answer, a lost connection is not', () => {
  for (const code of ['ERR_MEET_UNAVAILABLE', 'ERR_MEETUP_NOT_FOUND']) {
    assert.equal(retryMeetup(0, new AppError(code)), false);
  }
  assert.equal(retryMeetup(0, new AppError('ERR_NETWORK')), true);
  assert.equal(retryMeetup(3, new AppError('ERR_NETWORK')), false);
});

test('the mock asks as the server does, and the same join goes through afterwards', async () => {
  mockBehavior.currentUserId = 'user-ada';
  const db = createMockDatabase();
  const meetups = new MockMeetupRepository(db, mockBehavior);
  const access = new MockMeetAccessRepository(db, mockBehavior);
  assert.ok((await meetups.listMeetups()).length > 0);
  await assert.rejects(meetups.joinMeetup('meet-1', 'age-join'), refusal('ERR_MEET_ELIGIBILITY_REQUIRED'));
  const { guidelines, eligibility, profile } = await access.getState();
  assert.deepEqual([eligibility, profile], ['none', undefined]);
  await assert.rejects(
    access.checkIn('1995-05-17', guidelines.requiredVersion + 1, 'age-1'),
    refusal('ERR_MEET_GUIDELINES_OUTDATED'),
  );
  assert.equal(await access.checkIn('1995-05-17', guidelines.requiredVersion, 'age-2'), 'eligible');
  assert.equal((await access.getState()).eligibility, 'eligible');
  assert.equal(await meetups.joinMeetup('meet-1', 'age-join'), 7);
  await assert.rejects(
    access.checkIn('1990-05-17', guidelines.requiredVersion, 'age-3'),
    refusal('ERR_MEET_AGE_ALREADY_SET'),
  );
});

test('somebody under 18 is told no, and is shown no meet-ups but their own', async () => {
  mockBehavior.currentUserId = 'user-chidi';
  const db = createMockDatabase();
  const meetups = new MockMeetupRepository(db, mockBehavior);
  const access = new MockMeetAccessRepository(db, mockBehavior);
  assert.equal((await meetups.getMeetup('meet-2')).title, 'Morning run, Ikoyi bridge');
  const thisYear = new Date().getFullYear();
  assert.equal(await access.checkIn(`${thisYear - 15}-01-01`, 1, 'age-4'), 'refused');
  assert.equal((await access.getState()).eligibility, 'refused');
  await assert.rejects(meetups.joinMeetup('meet-2', 'age-join-2'), refusal('ERR_MEET_UNAVAILABLE'));
  // list_meetups and get_meetup of 20261222130000.
  await assert.rejects(meetups.listMeetups(), refusal('ERR_MEET_UNAVAILABLE'));
  await assert.rejects(meetups.getMeetup('meet-2'), refusal('ERR_MEETUP_NOT_FOUND'));
  // What they were to host is called off, and names nobody to them (20261222130200).
  const own = await meetups.getMeetup('meet-1');
  assert.deepEqual([own.isHost, own.status], [true, 'cancelled']);
  assert.deepEqual(await meetups.attendees('meet-1'), []);
  mockBehavior.currentUserId = 'user-keza';
  const open = (await meetups.listMeetups()).map((m) => m.id);
  assert.deepEqual(open, ['meet-2']);
});

test('with Meet off nothing is asked', async () => {
  mockBehavior.meetOn = false;
  mockBehavior.currentUserId = 'user-keza';
  const meetups = new MockMeetupRepository(createMockDatabase(), mockBehavior);
  assert.equal(await meetups.joinMeetup('meet-1', 'age-join-3'), 7);
});
