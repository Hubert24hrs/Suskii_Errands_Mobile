// Unit tests for the overview's waiting counts. Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { NAV_SECTIONS } from '../src/lib/access.ts';
import { dict } from '../src/lib/i18n.ts';
import { KIND_OF_STEP, VERIFICATION_TABS, tabOf } from '../src/lib/supabase/verificationMappers.ts';
import { waitingCards, waitingCount } from '../src/lib/waitingCounts.ts';
import { PERMISSIONS } from '../src/mocks/repos/permissions.ts';

const row = (over = {}) => ({
  country: 'NG', currency: 'NGN', dau: 0, activeJobs: 0, offersPerRequest: 0, openDisputes: 0, openSos: 0,
  ticketsWaiting: 2, kycWaiting: 1, withdrawalsWaiting: 0, payoutsByHandWaiting: 2, exportsWaiting: 1, reportsWaiting: 3, meetReportsWaiting: 4,
  ...over,
});
const queues = (roles, rows = [row()]) => waitingCards(rows, roles, PERMISSIONS).map((c) => c.queue);

test('each role sees the queues it can work, and no others', () => {
  assert.deepEqual(queues(['super_admin']), [
    'reports', 'meetReports', 'tickets', 'idChecks', 'withdrawals', 'payoutsByHand', 'exports',
  ]);
  assert.deepEqual(queues(['country_admin']), ['reports', 'tickets', 'idChecks']);
  assert.deepEqual(queues(['support_agent']), ['reports', 'tickets']);
  assert.deepEqual(queues(['verification_officer']), ['idChecks']);
  assert.deepEqual(queues(['finance_officer']), ['withdrawals', 'payoutsByHand']);
  assert.deepEqual(queues(['dispute_officer']), []);
  assert.deepEqual(queues(['finance_officer', 'meet_moderator']), ['meetReports', 'withdrawals', 'payoutsByHand']);
  assert.deepEqual(queues([]), []);
});

test('nothing waiting is a zero; a count the server did not send is no card at all', () => {
  assert.equal(waitingCount(0), 0);
  assert.equal(waitingCount(7), 7);
  // Number(null) is 0, which would say that nothing is waiting.
  assert.equal(waitingCount(null), undefined);
  assert.equal(waitingCount(undefined), undefined);

  const [withdrawals] = waitingCards([row()], ['finance_officer'], PERMISSIONS);
  assert.equal(withdrawals.count, 0);
  assert.deepEqual(queues(['super_admin'], [row({ meetReportsWaiting: undefined })]).includes('meetReports'), false);
  assert.deepEqual(waitingCards([], ['super_admin'], PERMISSIONS), []);
});

test('the counts of every country on screen are added up', () => {
  const cards = waitingCards(
    [row(), row({ country: 'RW', ticketsWaiting: 5 })],
    ['support_agent'],
    PERMISSIONS,
  );
  assert.equal(cards.find((c) => c.queue === 'tickets').count, 7);
});

test('every queue has its words, and leads to a page unless there is none', () => {
  const pages = new Set(NAV_SECTIONS.flatMap((s) => s.items.map((i) => i.href)));
  for (const { queue, href } of waitingCards([row()], ['super_admin'], PERMISSIONS)) {
    assert.ok(dict.dashboard.waiting[queue], queue);
    if (queue === 'exports') assert.equal(href, undefined);
    // The two pages of 2026-12-22 have their own tests.
    else if (queue !== 'reports' && queue !== 'meetReports') assert.ok(pages.has(href.split('#')[0]), href);
  }
});

test('every verification step the queue can return has a tab', () => {
  for (const kind of [...Object.values(KIND_OF_STEP), 'business_document']) {
    assert.ok(VERIFICATION_TABS.includes(kind), kind);
  }
  for (const kind of VERIFICATION_TABS) assert.ok(dict.verification.tabs[kind], kind);
});

test('a tab counts the rows that still wait, not the decided ones', () => {
  const items = [
    { kind: 'facial', status: 'queued' },
    { kind: 'facial', status: 'in_review' },
    { kind: 'facial', status: 'approved' },
    { kind: 'provider_details', status: 'in_review' },
  ];
  assert.equal(tabOf(items, 'facial').rows.length, 3);
  assert.equal(tabOf(items, 'facial').waiting, 2);
  assert.equal(tabOf(items, 'provider_details').waiting, 1);
  assert.equal(tabOf(items, 'id_document').waiting, 0);
});
