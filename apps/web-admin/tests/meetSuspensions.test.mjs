// Unit tests for the Suspensions tab's rules: who may lift or sign what, where a length starts and
// how old a birth date makes somebody. Run: npm test -w apps/web-admin
// The server's side is admin_meet_suspend, admin_meet_approve_ban, admin_meet_lift_suspension and
// admin_meet_correct_birth_date (supabase/migrations/20261126120300_meet_v5_safety.sql).
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

import { dict } from '../src/lib/i18n.ts';
import {
  BAN_REASONS,
  ageFrom,
  hasMeet,
  isRunning,
  mayAskForGood,
  mayLift,
  maySign,
  startingDays,
  stillSuspended,
  suspensionChoices,
  waitsForSignature,
} from '../src/lib/meetSuspensions.ts';
import { suspensionDays, suspensionEnd } from '../src/lib/meetSafety.ts';
import { MEET_SUSPENSION_REASONS } from '../src/mocks/types.ts';

const DAY = 86_400_000;
const now = new Date('2026-12-22T09:00:00Z');
const at = (days) => new Date(now.getTime() + days * DAY);

const moderator = { accountId: 'staff-1', superAdmin: false };
const superAdmin = { accountId: 'staff-2', superAdmin: true };

const suspension = (more = {}) => ({
  startsAt: at(-1),
  endsAt: at(6),
  liftedAt: undefined,
  decidedBy: moderator.accountId,
  approvalId: undefined,
  ...more,
});

test('a suspension runs until it ends or is lifted, and a permanent one until it is lifted', () => {
  assert.equal(isRunning(suspension(), now), true);
  assert.equal(isRunning(suspension({ endsAt: undefined }), now), true);
  assert.equal(isRunning(suspension({ endsAt: now }), now), false);
  assert.equal(isRunning(suspension({ liftedAt: at(-0.5) }), now), false);
  assert.equal(isRunning(suspension({ endsAt: undefined, liftedAt: at(-0.5) }), now), false);
});

test('a super admin lifts any suspension that is still running', () => {
  for (const more of [{}, { decidedBy: 'staff-9' }, { endsAt: at(364) }, { endsAt: undefined, approvalId: 'a' }]) {
    assert.equal(mayLift(suspension(more), superAdmin, now), true, JSON.stringify(more));
  }
  assert.equal(mayLift(suspension({ endsAt: at(-0.5) }), superAdmin, now), false);
  assert.equal(mayLift(suspension({ liftedAt: at(-0.5) }), superAdmin, now), false);
});

test('a moderator lifts only their own of up to 30 days that nobody asked to make permanent', () => {
  assert.equal(mayLift(suspension(), moderator, now), true);
  assert.equal(mayLift(suspension({ endsAt: at(29) }), moderator, now), true, '30 days exactly');
  assert.equal(mayLift(suspension({ endsAt: at(29.01) }), moderator, now), false);
  assert.equal(mayLift(suspension({ endsAt: undefined }), moderator, now), false);
  assert.equal(mayLift(suspension({ decidedBy: 'staff-9' }), moderator, now), false);
  assert.equal(mayLift(suspension({ decidedBy: undefined }), moderator, now), false);
  assert.equal(mayLift(suspension({ approvalId: 'approval-1' }), moderator, now), false);
});

test('the longest a moderator can give is one they can lift again', () => {
  const endsAt = suspensionEnd(30, false, now);
  assert.equal(mayLift(suspension({ startsAt: now, endsAt }), moderator, now), true);
});

test('the Directory leads to whoever Meet knows, somebody it refused for their age included', () => {
  // What the server says of an account that never opened Meet.
  const never = { profile: undefined, eligibility: undefined };
  assert.equal(hasMeet(never), false);
  assert.equal(hasMeet({ ...never, profile: { status: 'active' } }), true);
  assert.equal(hasMeet({ ...never, eligibility: { status: 'refused_minor' } }), true);
});

test('a permanent ban is signed by a super admin, never by who asked or who it is about', () => {
  const ban = { accountId: 'person-1', requestedBy: 'staff-9' };
  assert.equal(maySign(ban, superAdmin), true);
  assert.equal(maySign(ban, moderator), false);
  assert.equal(maySign({ ...ban, requestedBy: superAdmin.accountId }, superAdmin), false);
  assert.equal(maySign({ ...ban, accountId: superAdmin.accountId }, superAdmin), false);
});

test('a moderator asks for a permanent ban like a super admin, for three reasons and no other', () => {
  const offered = MEET_SUSPENSION_REASONS.filter((reason) => mayAskForGood(reason, []));
  assert.deepEqual(offered, ['underage', 'child_safety', 'ban_evasion']);
  assert.equal(mayAskForGood('', []), false);

  // One request is enough: while it waits, that is the one to sign, also after its suspension ended.
  const asked = suspension({ banRequested: true });
  assert.equal(mayAskForGood('underage', [asked]), false);
  assert.equal(mayAskForGood('underage', [{ ...asked, endsAt: at(-3) }]), false);
  assert.equal(mayAskForGood('underage', [{ ...asked, liftedAt: at(-3) }]), true);
  assert.equal(mayAskForGood('underage', [suspension({ banRequested: false })]), true);

  // The steps ask whoever suspends for it, and nobody else will.
  const { review, content } = dict.meetSafety;
  for (const step of [review.steps.underage, review.steps.list[2], content.urgent.list[1]]) {
    assert.match(step, /open them in Suspensions below and suspend them .*For good as the length/);
  }

  // What each is told of who signs: a moderator's may be signed by the only super admin there is.
  const { signers, forGood, forGoodHint, doneForGood } = dict.meetSafety.suspensions.suspend;
  assert.equal(signers.moderator, 'a super admin');
  assert.equal(signers.superAdmin, 'another super admin');
  for (const text of [forGood, forGoodHint, doneForGood]) assert.ok(text.includes('{who}'), text);
});

test('a permanent ban is still signed after the suspension it came with has ended', () => {
  const asked = suspension({ banRequested: true, approvalId: 'approval-1' });
  const choices = (more, viewer = superAdmin) =>
    suspensionChoices('person-1', { ...asked, ...more }, viewer, now);
  assert.deepEqual(choices({}), { sign: true, lift: true });
  const ended = { endsAt: at(-3) };
  assert.equal(waitsForSignature({ ...asked, ...ended }), true);
  assert.deepEqual(choices(ended), { sign: true, lift: false });
  assert.deepEqual(choices({ ...ended, decidedBy: superAdmin.accountId }), { sign: false, lift: false });
  assert.deepEqual(choices(ended, moderator), { sign: false, lift: false });
  // Lifting the suspension cancelled the request with it, and a signed one has no end date.
  assert.deepEqual(choices({ liftedAt: at(-1) }), { sign: false, lift: false });
  assert.deepEqual(choices({ endsAt: undefined, banRequested: false }), { sign: false, lift: true });
});

test('the list of bans to sign says whether the person may be back on Meet', () => {
  // A request does not say when its suspension ends: 30 days after it for a moderator's, 365 for a
  // super admin's.
  assert.equal(stillSuspended(at(-29.9), now), 'yes');
  assert.equal(stillSuspended(at(-30), now), 'maybe');
  assert.equal(stillSuspended(at(-364.9), now), 'maybe');
  assert.equal(stillSuspended(at(-365), now), 'no');
  // Another suspension, or a report about a child, may still keep them off.
  const { still } = dict.meetSafety.suspensions.bans;
  assert.match(still.no, /unless something else keeps them off/);
  assert.match(still.maybe, /may be back on Meet/);
  const sql = readFileSync(
    new URL('../../../supabase/migrations/20261126120300_meet_v5_safety.sql', import.meta.url),
    'utf8',
  );
  assert.match(sql, /THEN interval '365 days' ELSE interval '30 days' END/);
});

test('only the reasons the server takes for a permanent ban offer one', () => {
  const sql = readFileSync(
    new URL('../../../supabase/migrations/20261126120300_meet_v5_safety.sql', import.meta.url),
    'utf8',
  );
  const list = /p_until IS NULL AND p_reason_code NOT IN \(([^)]*)\)/.exec(sql)[1];
  assert.deepEqual([...BAN_REASONS].sort(), list.match(/\w+/g).sort());
  for (const reason of BAN_REASONS) assert.ok(MEET_SUSPENSION_REASONS.includes(reason), reason);
});

test('the length starts at the longest for a child, at a month for money and at a week else', () => {
  assert.equal(startingDays('underage', false), 30);
  assert.equal(startingDays('child_safety', true), 365);
  assert.equal(startingDays('ban_evasion', true), 365);
  assert.equal(startingDays('scam', true), 30);
  assert.equal(startingDays('solicitation', false), 30);
  assert.equal(startingDays('harassment', true), 7);
  assert.equal(startingDays('', true), 7);
  // Every start is one of the lengths on offer.
  for (const superAdminToo of [false, true]) {
    for (const reason of ['', ...MEET_SUSPENSION_REASONS]) {
      const days = startingDays(reason, superAdminToo);
      assert.ok(suspensionDays('other', superAdminToo).includes(days), `${reason}: ${days}`);
    }
  }
});

test('a birth date makes somebody a year older on the day itself', () => {
  assert.equal(ageFrom('2008-12-22', now), 18);
  assert.equal(ageFrom('2008-12-23', now), 17);
  assert.equal(ageFrom('2008-11-30', now), 18);
  assert.equal(ageFrom('2009-01-01', now), 17);
  assert.equal(ageFrom('1990-06-15', now), 36);
  // Born on 29 February: a year older on 1 March when there is no 29th, as the server counts.
  assert.equal(ageFrom('2008-02-29', new Date('2026-02-28T12:00:00Z')), 17);
  assert.equal(ageFrom('2008-02-29', new Date('2026-03-01T00:00:00Z')), 18);
});

test('a date that is not one, is not there yet or is a hundred years back has no age', () => {
  for (const text of ['', '2008', '22-12-2008', '2008-13-01', '2008-02-30', '2027-01-01', '2026-12-23', '1926-12-22']) {
    assert.equal(ageFrom(text, now), undefined, text);
  }
  assert.equal(ageFrom('1926-12-23', now), 99);
  assert.equal(ageFrom('2026-12-22', now), 0);
});

test('the words that count somebody\'s age can carry the number', () => {
  const { correct } = dict.meetSafety.suspensions;
  for (const text of [correct.makesThem, correct.done]) assert.ok(text.includes('{n}'), text);
});
