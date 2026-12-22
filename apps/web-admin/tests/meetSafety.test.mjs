// Unit tests for the Meet safety page's rules: what may be done with a report, the order they come
// in, how a deadline reads and how long a suspension runs. Run: npm test -w apps/web-admin
// The server's side is admin_meet_resolve_report and admin_meet_suspend
// (supabase/migrations/20261126120300_meet_v5_safety.sql).
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

import { dict } from '../src/lib/i18n.ts';
import {
  afterSuspension,
  closeOutcome,
  closeTakesDown,
  defaultSuspensionDays,
  dueText,
  isOpenReport,
  leavesContent,
  moneyHint,
  noteRequired,
  onlyDismiss,
  policeStep,
  reportActions,
  showsAgain,
  sortReports,
  suspensionDays,
  suspensionEnd,
  suspensionReasonFor,
} from '../src/lib/meetSafety.ts';
import { PERMISSIONS } from '../src/mocks/repos/permissions.ts';
import { MEET_SUSPENSION_REASONS } from '../src/mocks/types.ts';

const HOUR = 3_600_000;
const DAY = 24 * HOUR;
const now = new Date('2026-12-22T09:00:00Z');
const at = (ms) => new Date(now.getTime() + ms);

const moderator = { accountId: 'staff-1', superAdmin: false };
const superAdmin = { accountId: 'staff-2', superAdmin: true };

const report = (more = {}) => ({
  status: 'open',
  reason: 'harassment',
  caseId: 'case-1',
  subjectId: 'person-1',
  reporterId: 'person-2',
  suspendedUntil: undefined,
  held: false,
  ...more,
});
const actions = (r, viewer = moderator) => reportActions(r, viewer, now).actions;

// ------------------------------------------------------------------- a child who may be in danger

const police = (subjectCountry, reporterCountry) =>
  policeStep(
    subjectCountry,
    reporterCountry,
    { ...dict.meetSafety.police, shortCode: dict.sos.emergency.shortCodeNote },
    (code) => dict.dashboard.countries[code],
  );

test('a report about somebody in Rwanda sends staff to the police in Rwanda, from a phone there', () => {
  // Whoever sent it may be somewhere else: that is not where the child is.
  const step = police('RW', 'NG');
  assert.match(step, /call the police first: 112 in Rwanda, where the person this is about has their account/);
  assert.match(step, /the country the phone is in, so dial it from a phone in Rwanda\.$/);
  assert.doesNotMatch(step, /Nigeria/);
  assert.match(police('NG', 'RW'), /112 in Nigeria, .* dial it from a phone in Nigeria\.$/);
});

test('when only the country of the person who reported it is known, the step says whose it is', () => {
  const step = police(undefined, 'RW');
  assert.match(step, /112 in Rwanda, where the person who reported it has their account\. We do not know the country of the person it is about\./);
  assert.match(step, /dial it from a phone in Rwanda\.$/);
  assert.doesNotMatch(police('RW', 'NG'), /do not know/);
});

test('with no country at all the step says so and names both numbers it has', () => {
  const step = police(undefined, undefined);
  assert.match(step, /call the police first: 112 in Nigeria and in Rwanda\. We do not know which country this is about\./);
  assert.match(step, /dial it from a phone in that country\.$/);
});

test('no number is given for a country whose number we have not checked', () => {
  const step = police('KE', 'NG');
  assert.match(step, /call the police first, in Kenya, where the person this is about has their account\./);
  assert.match(step, /from a phone in Kenya\.$/);
  assert.doesNotMatch(step, /\d|Nigeria/);
  for (const text of [step, police('RW'), police(undefined, 'CI'), police()]) {
    assert.doesNotMatch(text, /[{}]|undefined/, text);
  }
});

// ------------------------------------------------------------------------------------ the list

test('child safety and under 18 come first whatever their deadline, then the nearest deadline', () => {
  const list = [
    { id: 'spam', reason: 'spam', dueAt: at(-HOUR) },
    { id: 'child', reason: 'child_safety', dueAt: at(2 * HOUR) },
    { id: 'hate', reason: 'hate', dueAt: at(-2 * HOUR) },
    { id: 'under18', reason: 'underage', dueAt: at(HOUR) },
  ];
  assert.deepEqual(
    sortReports(list, false).map((r) => r.id),
    ['under18', 'child', 'hate', 'spam'],
  );
  assert.equal(list[0].id, 'spam', 'the list given is left as it was');
});

test('closed reports keep the urgent ones on top, and the newest first below', () => {
  const list = [
    { id: 'old', reason: 'spam', dueAt: at(0), resolvedAt: at(-3 * DAY) },
    { id: 'new', reason: 'spam', dueAt: at(0), resolvedAt: at(-DAY) },
    { id: 'child', reason: 'child_safety', dueAt: at(0), resolvedAt: at(-9 * DAY) },
  ];
  assert.deepEqual(
    sortReports(list, true).map((r) => r.id),
    ['child', 'new', 'old'],
  );
});

test('a deadline reads as the time that is left, or the time since it passed', () => {
  const due = (ms) => dueText(at(ms), now, dict.meetSafety.due);
  assert.deepEqual(due(80 * 60_000), { text: 'Due in 1 h 20 min', overdue: false });
  assert.deepEqual(due(5 * 60_000 + 59_000), { text: 'Due in 5 min', overdue: false });
  assert.deepEqual(due(30_000), { text: 'Due in under 1 min', overdue: false });
  assert.deepEqual(due(27 * HOUR), { text: 'Due in 1 d 3 h', overdue: false });
  assert.deepEqual(due(-(3 * HOUR + 10 * 60_000)), { text: 'Overdue by 3 h 10 min', overdue: true });
  assert.deepEqual(due(-50 * HOUR), { text: 'Overdue by 2 d 2 h', overdue: true });
});

// ------------------------------------------------------------------------- what may be done with it

test('an ordinary report about content offers everything', () => {
  assert.deepEqual(actions(report()), [
    'take', 'dismiss', 'remove', 'warn', 'pause', 'suspend', 'escalate',
  ]);
});

test('a report somebody took is not offered to be taken again', () => {
  assert.ok(!actions(report({ status: 'reviewing' })).includes('take'));
});

test('content can be removed only when a case stands behind it: a profile has none', () => {
  assert.ok(!actions(report({ caseId: undefined })).includes('remove'));
});

test('asking for money is suspended, dismissed or escalated, and nothing milder', () => {
  for (const reason of ['scam_or_money_request', 'asking_for_gifts']) {
    assert.deepEqual(actions(report({ reason })), ['take', 'dismiss', 'suspend', 'escalate'], reason);
  }
});

test('child safety and under 18 never warn the person or pause them, which would also close the report', () => {
  for (const reason of ['child_safety', 'underage']) {
    const offered = actions(report({ reason, caseId: undefined }));
    assert.deepEqual(offered, ['take', 'dismiss', 'suspend', 'escalate'], reason);
  }
});

test('a report that names nobody, or whose account was deleted, has nobody to act on', () => {
  assert.deepEqual(
    actions(report({ reason: 'child_safety', caseId: undefined, subjectId: undefined })),
    ['take', 'dismiss', 'escalate'],
  );
  assert.deepEqual(actions(report({ subjectId: undefined })), [
    'take', 'dismiss', 'remove', 'escalate',
  ]);
});

test('your own report is never yours to decide, whichever side of it you are on', () => {
  for (const viewer of [moderator, superAdmin]) {
    for (const side of ['reporterId', 'subjectId']) {
      assert.deepEqual(reportActions(report({ [side]: viewer.accountId }), viewer, now), {
        actions: [],
        blocked: 'own',
      });
    }
  }
});

test('an escalated report is a super admin\'s, and is not escalated again', () => {
  const escalated = report({ status: 'escalated' });
  assert.deepEqual(reportActions(escalated, moderator, now), { actions: [], blocked: 'escalated' });
  assert.deepEqual(actions(escalated, superAdmin), ['dismiss', 'remove', 'warn', 'pause', 'suspend']);
});

test('a closed report offers nothing', () => {
  for (const status of ['actioned', 'dismissed']) {
    assert.equal(isOpenReport(status), false);
    assert.deepEqual(reportActions(report({ status }), superAdmin, now), {
      actions: [],
      blocked: 'closed',
    });
  }
});

// ----------------------------------------------------------------- suspending, and closing after it

test('once somebody is suspended the open report can be closed as suspended', () => {
  assert.equal(closeOutcome(report(), now), undefined);
  const suspended = report({ suspendedUntil: at(DAY) });
  assert.equal(closeOutcome(suspended, now), 'suspended');
  assert.ok(actions(suspended).includes('close'));
  assert.equal(closeOutcome(report({ suspendedUntil: 'permanent' }), now), 'suspended');
  assert.equal(closeOutcome(report({ suspendedUntil: at(-1) }), now), undefined, 'it has ended');
});

test('a money report closes as suspended only with 30 days or more left', () => {
  const money = (ms) => report({ reason: 'asking_for_gifts', suspendedUntil: at(ms) });
  assert.equal(closeOutcome(money(29 * DAY), now), undefined);
  assert.equal(closeOutcome(money(31 * DAY), now), 'suspended');
  assert.equal(
    closeOutcome(report({ reason: 'asking_for_gifts', suspendedUntil: 'permanent' }), now),
    'suspended',
  );
});

test('a super admin is told that a moderator\'s 30 days are too short to close a money report', () => {
  const hint = (more, viewer = superAdmin) =>
    moneyHint(report({ reason: 'scam_or_money_request', ...more }), viewer, now);
  assert.equal(hint({}, moderator), 'money');
  assert.equal(hint({}), 'moneyOwn');
  assert.equal(hint({ status: 'escalated', suspendedUntil: at(29 * DAY) }), 'moneyLonger');
  assert.equal(hint({ suspendedUntil: at(-DAY) }), 'moneyOwn', 'it has ended');
  assert.equal(hint({ suspendedUntil: at(31 * DAY) }), undefined, 'it can be closed');
  assert.equal(hint({ suspendedUntil: 'permanent' }), undefined);
  assert.equal(hint({ reason: 'spam', suspendedUntil: at(DAY) }), undefined);
});

test('a money report whose account was deleted can only be dismissed, and says so', () => {
  const gone = { subjectId: undefined };
  const money = report({ reason: 'asking_for_gifts', ...gone });
  assert.ok(onlyDismiss(money));
  assert.equal(moneyHint(money, moderator, now), undefined);
  assert.ok(onlyDismiss(report({ caseId: undefined, ...gone })));
  assert.ok(!onlyDismiss(report(gone)), 'its content can be removed');
  assert.ok(!onlyDismiss(report({ caseId: undefined })), 'somebody can be suspended');
});

test('an urgent report whose content was removed can be closed without a suspension', () => {
  assert.equal(closeOutcome(report({ reason: 'child_safety' }), now), 'content_removed');
  assert.equal(
    closeOutcome(report({ reason: 'child_safety', caseId: undefined }), now),
    undefined,
  );
});

test('content removed from an ordinary report that is kept open leaves the rest, and a way to close it', () => {
  const removed = report({ contentRemoved: true });
  assert.deepEqual(actions(removed), [
    'take', 'dismiss', 'warn', 'pause', 'suspend', 'escalate', 'close',
  ]);
  assert.equal(closeOutcome(removed, now), 'content_removed');
});

test('closing an urgent report takes its content down, or its case would set the alarm off again', () => {
  for (const reason of ['child_safety', 'underage']) {
    const suspended = report({ reason, suspendedUntil: at(DAY) });
    assert.equal(closeOutcome(suspended, now), 'suspended');
    assert.equal(closeTakesDown(suspended), true, reason);
    assert.equal(closeTakesDown({ ...suspended, contentRemoved: true }), false, 'done already');
    assert.equal(closeTakesDown({ ...suspended, caseId: undefined }), false, 'a profile has no case');
  }
  assert.equal(closeTakesDown(report({ suspendedUntil: at(DAY) })), false);
});

test('what leaves the reported content where it is says so', () => {
  for (const action of ['warn', 'pause', 'suspend']) {
    assert.equal(leavesContent(action, report()), true, action);
    assert.equal(leavesContent(action, report({ contentRemoved: true })), false, action);
    assert.equal(leavesContent(action, report({ caseId: undefined })), false, action);
  }
  const suspended = { suspendedUntil: at(DAY) };
  assert.equal(leavesContent('close', report(suspended)), true);
  assert.equal(leavesContent('close', report({ ...suspended, reason: 'underage' })), false);
  assert.equal(leavesContent('remove', report()), false);
});

test('a suspension closes the report, but never an urgent one, and sends a money one up', () => {
  assert.equal(afterSuspension(report(), moderator), 'suspended');
  for (const reason of ['child_safety', 'underage']) {
    assert.equal(afterSuspension(report({ reason }), moderator), null, reason);
    assert.equal(afterSuspension(report({ reason }), superAdmin), null, reason);
  }
  const money = report({ reason: 'scam_or_money_request' });
  assert.equal(afterSuspension(money, moderator), 'escalated');
  assert.equal(afterSuspension(money, superAdmin), 'suspended');
});

test('closing a report that hid a profile shows it again, unless the person is suspended', () => {
  const held = report({ reason: 'child_safety', held: true });
  for (const action of ['dismiss', 'warn', 'pause', 'close']) {
    assert.equal(showsAgain(action, held, now), true, action);
    assert.equal(showsAgain(action, report(), now), false, `${action}, nothing was hidden`);
    for (const suspendedUntil of ['permanent', at(DAY)]) {
      assert.equal(showsAgain(action, { ...held, suspendedUntil }, now), false, action);
    }
  }
  // These leave the report open, and the profile hidden with it.
  for (const action of ['take', 'suspend', 'escalate', 'remove']) {
    assert.equal(showsAgain(action, held, now), false, action);
  }
  assert.equal(showsAgain('remove', report({ held: true }), now), true, 'an ordinary one is closed');
});

test('every length on offer is one the server takes, on a laptop up to half an hour fast', () => {
  const late = now.getTime() - 30 * 60_000;
  for (const [viewer, most] of [[moderator, 30], [superAdmin, 365]]) {
    for (const reason of ['spam', 'child_safety', 'asking_for_gifts']) {
      for (const days of suspensionDays(reason, viewer.superAdmin)) {
        const end = suspensionEnd(days, viewer.superAdmin, now).getTime();
        assert.ok(end <= late + most * DAY, `${reason}: ${days} days`);
        assert.ok(end > now.getTime());
      }
    }
  }
});

test('a super admin\'s shortest suspension for money still closes the report hours later', () => {
  const [shortest] = suspensionDays('asking_for_gifts', true);
  const suspendedUntil = suspensionEnd(shortest, true, now);
  const later = at(12 * HOUR);
  assert.equal(
    closeOutcome(report({ reason: 'asking_for_gifts', suspendedUntil }), later),
    'suspended',
  );
});

test('child safety and under 18 start from the longest the role allows', () => {
  assert.equal(defaultSuspensionDays('underage', false), 30);
  assert.equal(defaultSuspensionDays('child_safety', true), 365);
  assert.equal(defaultSuspensionDays('spam', true), 7);
  assert.equal(defaultSuspensionDays('asking_for_gifts', false), 30);
  assert.equal(defaultSuspensionDays('asking_for_gifts', true), 31);
});

test('a note is needed to dismiss, suspend or escalate', () => {
  assert.deepEqual(
    ['take', 'dismiss', 'remove', 'warn', 'pause', 'suspend', 'escalate', 'close'].filter(noteRequired),
    ['dismiss', 'suspend', 'escalate'],
  );
});

// ------------------------------------------------------------------------------ words and contract

const catalogue = JSON.parse(
  readFileSync(new URL('../../../contracts/v1/rpc-catalog/index.json', import.meta.url), 'utf8'),
);
const functions = new Map(
  Object.values(catalogue)
    .flat()
    .filter((f) => f !== null && typeof f === 'object' && 'name' in f)
    .map((f) => [f.name, f]),
);
// Taking a report asks for no code, so it goes with the reads.
const READS = [
  'admin_meet_report_queue', 'admin_meet_report_detail', 'admin_meet_moderation_queue',
  'admin_meet_take_report',
];
const DECISIONS = [
  'admin_meet_resolve_report', 'admin_meet_decide_case', 'admin_meet_suspend',
  'admin_meet_lift_suspension',
];
const APPROVALS = [
  'admin_meet_approve_ban', 'admin_meet_correct_birth_date', 'admin_meet_readiness',
  'admin_meet_set_readiness', 'admin_meet_testers', 'admin_meet_set_tester',
];

test('the page is open to exactly the roles the functions behind it answer', () => {
  for (const [action, names] of [
    ['meetSafety.read', READS],
    ['meetSafety.act', DECISIONS],
    ['meetSafety.approve', APPROVALS],
  ]) {
    for (const name of names) {
      assert.deepEqual(
        [...PERMISSIONS[action]].sort(),
        [...functions.get(name).requires.admin_roles].sort(),
        name,
      );
    }
  }
});

test('every refusal those functions raise has words', () => {
  for (const name of [...READS, ...DECISIONS, ...APPROVALS, 'admin_meet_user_summary']) {
    for (const code of functions.get(name).errors) assert.ok(dict.errors[code], `${name}: ${code}`);
  }
});

test('every reason a member can give has words and a suspension reason the server accepts', () => {
  const reasons = [
    'underage', 'child_safety', 'fake_or_impersonation', 'scam_or_money_request',
    'asking_for_gifts', 'sexual_content', 'harassment', 'hate', 'threat_or_violence',
    'contact_sharing', 'spam', 'offline_safety', 'other',
  ];
  for (const reason of reasons) {
    assert.ok(dict.meetSafety.reasons[reason], reason);
    assert.ok(MEET_SUSPENSION_REASONS.includes(suspensionReasonFor(reason)), reason);
  }
  assert.equal(suspensionReasonFor('underage'), 'underage');
  assert.equal(suspensionReasonFor('child_safety'), 'child_safety');
  assert.equal(suspensionReasonFor('a_new_reason'), 'other');
  for (const reason of MEET_SUSPENSION_REASONS) {
    assert.ok(dict.meetSafety.review.person.suspensionReasons[reason], reason);
  }
});
