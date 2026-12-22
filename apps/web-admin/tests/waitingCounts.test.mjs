// Unit tests for the overview's waiting counts. Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { test } from 'node:test';

import './support/console.mjs';

import { NAV_SECTIONS } from '../src/lib/access.ts';
import { dict } from '../src/lib/i18n.ts';
import { KIND_OF_STEP, VERIFICATION_TABS, tabOf } from '../src/lib/supabase/verificationMappers.ts';
import { waitingCards, waitingCount } from '../src/lib/waitingCounts.ts';
import { PERMISSIONS } from '../src/mocks/repos/permissions.ts';

const { SupabaseMetricsRepository } = await import('../src/lib/supabase/sessionRepository.ts');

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

/** What the console makes of one row of `admin_overview`, read the way the page reads it. */
async function cardsFor(answer, roles) {
  const repository = new SupabaseMetricsRepository({ rpcRows: async () => [answer] });
  return waitingCards(await repository.getOverview(), roles, PERMISSIONS);
}

/** The columns of the newest `admin_overview` in the migrations, in its own words. */
function overviewColumns() {
  const folder = new URL('../../../supabase/migrations/', import.meta.url);
  const newest = readdirSync(folder)
    .filter((name) => name.endsWith('.sql'))
    .sort()
    .map((name) => readFileSync(new URL(name, folder), 'utf8'))
    .map((sql) => sql.match(/FUNCTION public\.admin_overview\(\)\s+RETURNS TABLE \(([\s\S]*?)\)\s+LANGUAGE/))
    .findLast((found) => found !== null);
  return newest[1].split(',').map((column) => column.trim().split(/\s+/)[0]);
}

test('the server sends every count the console shows, and the console shows every one it sends', async () => {
  const columns = overviewColumns();
  const cards = await cardsFor(Object.fromEntries(columns.map((column) => [column, 1])), ['super_admin']);
  const notSent = cards.filter((card) => card.count === null).map((card) => card.queue);
  assert.deepEqual(
    notSent,
    [],
    'admin_overview does not send these counts: the console waits for 20261222120510_staff_queues.sql',
  );
  assert.equal(cards.length, columns.filter((column) => column.endsWith('_waiting')).length);
});

test('a count an older server does not send is a card that says so, to those who can work it', async () => {
  const older = { country_code: 'NG', currency: 'NGN' };
  const cards = await cardsFor(older, ['support_agent']);
  assert.deepEqual(cards.map((card) => [card.queue, card.count]), [['reports', null], ['tickets', null]]);
  assert.match(dict.dashboard.waiting.notReadHint, /could not be read/);
  // One country short is not a total of the others.
  assert.equal(waitingCards([row(), row({ ticketsWaiting: NaN })], ['support_agent'], PERMISSIONS)[1].count, null);
  // Null is the server's "not for you", and shows no card.
  assert.deepEqual(await cardsFor({ ...older, tickets_waiting: null, reports_waiting: 0 }, ['support_agent']), [
    { queue: 'reports', href: '/reports', count: 0 },
  ]);
});

test('nothing waiting is a zero; a count that is not for this person is no card at all', () => {
  assert.equal(waitingCount(0), 0);
  assert.equal(waitingCount(7), 7);
  // Number(null) is 0, which would say that nothing is waiting.
  assert.equal(waitingCount(null), undefined);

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
