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
  mayLift,
  maySign,
  startingDays,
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

test('a permanent ban is signed by another super admin, never by who asked or who it is about', () => {
  const ban = { accountId: 'person-1', requestedBy: 'staff-9' };
  assert.equal(maySign(ban, superAdmin), true);
  assert.equal(maySign(ban, moderator), false);
  assert.equal(maySign({ ...ban, requestedBy: superAdmin.accountId }, superAdmin), false);
  assert.equal(maySign({ ...ban, accountId: superAdmin.accountId }, superAdmin), false);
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
