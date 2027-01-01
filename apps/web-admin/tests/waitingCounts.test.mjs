// Unit tests for the overview's waiting counts. Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { test } from 'node:test';

import './support/console.mjs';

import { NAV_SECTIONS, visibleNav } from '../src/lib/access.ts';
import { dict } from '../src/lib/i18n.ts';
import { KIND_OF_STEP, VERIFICATION_TABS, tabOf } from '../src/lib/supabase/verificationMappers.ts';
import { cardHint, menuCounts, waitingCards, waitingCount } from '../src/lib/waitingCounts.ts';
import { PERMISSIONS } from '../src/mocks/repos/permissions.ts';

const { SupabaseMetricsRepository } = await import('../src/lib/supabase/sessionRepository.ts');
const mocks = await import('../src/mocks/repositories.ts');

const row = (over = {}) => ({
  country: 'NG', currency: 'NGN', dau: 0, activeJobs: 0, offersPerRequest: 0, openDisputes: 0, openSos: 0,
  ticketsWaiting: 2, kycWaiting: 1, withdrawalsWaiting: 0, payoutsByHandWaiting: 2, exportsWaiting: 1, reportsWaiting: 3, meetReportsWaiting: 4,
  meetSelfiesWaiting: 2, meetSelfiesOldestHours: 9,
  ...over,
});
const queues = (roles, rows = [row()]) => waitingCards(rows, roles, PERMISSIONS).map((c) => c.queue);

test('each role sees the queues it can work, and no others', () => {
  assert.deepEqual(queues(['super_admin']), [
    'reports', 'meetReports', 'meetSelfies', 'tickets', 'idChecks', 'withdrawals', 'payoutsByHand', 'exports',
  ]);
  assert.deepEqual(queues(['country_admin']), ['reports', 'tickets', 'idChecks']);
  assert.deepEqual(queues(['support_agent']), ['reports', 'tickets']);
  assert.deepEqual(queues(['verification_officer']), ['meetSelfies', 'idChecks']);
  assert.deepEqual(queues(['finance_officer']), ['withdrawals', 'payoutsByHand']);
  assert.deepEqual(queues(['dispute_officer']), []);
  assert.deepEqual(queues(['finance_officer', 'meet_moderator']), [
    'meetReports', 'meetSelfies', 'withdrawals', 'payoutsByHand',
  ]);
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

/** The card of the Meet selfies, from what the server answers. */
const selfies = async (answer, roles = ['verification_officer']) =>
  (await cardsFor({ country_code: 'NG', currency: 'NGN', ...answer }, roles)).find(
    (card) => card.queue === 'meetSelfies',
  );

test('the card of the Meet selfies says how many wait and for how long, and leads to them', async () => {
  const card = await selfies({ meet_selfies_waiting: 3, meet_selfies_oldest_hours: 26 });
  assert.deepEqual(card, { queue: 'meetSelfies', href: '/meet-verification', count: 3, oldestHours: 26 });
  assert.equal(dict.dashboard.waiting.meetSelfies, 'Meet selfies to check');
  assert.equal(cardHint(card, dict.dashboard), 'The oldest has waited 26 hours.');

  const none = await selfies({ meet_selfies_waiting: 0, meet_selfies_oldest_hours: null });
  assert.deepEqual(none, { queue: 'meetSelfies', href: '/meet-verification', count: 0 });
  assert.equal(cardHint(none, dict.dashboard), undefined);

  // The server is older than this console: the card says that nobody counted.
  const notRead = await selfies({});
  assert.deepEqual(notRead, { queue: 'meetSelfies', href: '/meet-verification', count: null });
  assert.equal(cardHint(notRead, dict.dashboard), dict.dashboard.waiting.notReadHint);
});

test('only those who open the page of the selfies get their card', async () => {
  const waiting = { meet_selfies_waiting: 3, meet_selfies_oldest_hours: 26 };
  for (const role of Object.keys(dict.roles)) {
    const sees = visibleNav([role], PERMISSIONS)
      .flatMap((section) => section.items)
      .some((page) => page.href === '/meet-verification');
    assert.equal((await selfies(waiting, [role])) !== undefined, sees, role);
  }
  // The server's own "not for you".
  assert.equal(await selfies({ meet_selfies_waiting: null, meet_selfies_oldest_hours: null }), undefined);
});

test('over several countries the oldest is the oldest of them all', () => {
  const ages = (...hours) =>
    waitingCards(
      hours.map((h) => row({ meetSelfiesWaiting: h === undefined ? 0 : 1, meetSelfiesOldestHours: h })),
      ['verification_officer'],
      PERMISSIONS,
    )[0];
  assert.deepEqual(ages(5, 40, undefined), {
    queue: 'meetSelfies', href: '/meet-verification', count: 2, oldestHours: 40,
  });
  assert.equal('oldestHours' in ages(undefined, undefined), false);
  assert.equal(ages(0).oldestHours, 0);
});

test('an age is told in hours, and in days from the second day on', () => {
  const told = (oldestHours) => cardHint({ queue: 'meetSelfies', href: '/', count: 1, oldestHours }, dict.dashboard);
  assert.equal(told(0), 'The oldest has waited less than an hour.');
  assert.equal(told(1), 'The oldest has waited 1 hour.');
  assert.equal(told(2), 'The oldest has waited 2 hours.');
  assert.equal(told(47), 'The oldest has waited 47 hours.');
  assert.equal(told(48), 'The oldest has waited 2 days.');
  assert.equal(told(71), 'The oldest has waited 2 days.');
  assert.equal(told(72), 'The oldest has waited 3 days.');
});

test('the other cards have the line they had', () => {
  const lines = waitingCards([row()], ['super_admin'], PERMISSIONS)
    .filter((card) => card.queue !== 'meetSelfies')
    .map((card) => [card.queue, cardHint(card, dict.dashboard)]);
  for (const [queue, line] of lines) {
    assert.equal(line, queue === 'exports' ? dict.dashboard.waiting.exportsHint : undefined, queue);
  }
});

test('the menu shows how many selfies wait beside their page, and nothing beside the others', () => {
  const menu = (roles, over) => menuCounts(waitingCards([row(over), row({ country: 'RW' })], roles, PERMISSIONS));
  assert.deepEqual(menu(['super_admin']), { '/meet-verification': 4 });
  assert.deepEqual(menu(['verification_officer']), { '/meet-verification': 4 });
  assert.deepEqual(menu(['support_agent']), {});
  assert.deepEqual(menu(['country_admin']), {});
  // Not a zero, and not a dash for a number that was not read.
  assert.deepEqual(menuCounts(waitingCards([row({ meetSelfiesWaiting: 0 })], ['super_admin'], PERMISSIONS)), {});
  assert.deepEqual(menu(['super_admin'], { meetSelfiesWaiting: NaN }), {});
  assert.equal(dict.nav.waiting.replace('{n}', '4'), '4 waiting');
});

test('the count stands beside the link of the menu, so the link keeps the name of its page', () => {
  const shell = readFileSync(new URL('../src/components/AppShell.tsx', import.meta.url), 'utf8');
  const item = shell.slice(shell.indexOf('<li key={item.href}'), shell.indexOf('</li>'));
  const [link, beside] = item.split('</Link>');
  assert.match(link, /\{item\.label\}\s*$/);
  assert.doesNotMatch(link, /count|waiting/);
  assert.match(beside, /\{count\}/);
  assert.match(beside, /waitingLabel/);
  assert.match(beside, /pointer-events-none/, 'a click on the number opens the page');
});

test('in the demo a decision takes the selfie off the count', async () => {
  const db = mocks.createMockDatabase();
  const { latencyMs } = mocks.mockBehavior;
  mocks.mockBehavior.latencyMs = 0;
  try {
    const now = new Date();
    db.session = { adminId: 'admin-amina', expiresAt: new Date(now.getTime() + 60_000), reauthenticatedAt: now };
    const overview = new mocks.MockMetricsRepository(db, mocks.mockBehavior);
    const read = async () =>
      waitingCards(await overview.getOverview(), ['super_admin'], PERMISSIONS).find((c) => c.queue === 'meetSelfies');
    assert.deepEqual(await read(), {
      queue: 'meetSelfies', href: '/meet-verification', count: 2, oldestHours: 9,
    });
    const list = new mocks.MockMeetVerificationRepository(db, mocks.mockBehavior);
    const [oldest, other] = await list.listQueue();
    await list.decide(oldest.id, true, null, 'key-of-the-first');
    assert.deepEqual(await read(), {
      queue: 'meetSelfies', href: '/meet-verification', count: 1, oldestHours: 2,
    });
    await list.decide(other.id, false, 'not_clear', 'key-of-the-other');
    assert.deepEqual(await read(), { queue: 'meetSelfies', href: '/meet-verification', count: 0 });
  } finally {
    mocks.mockBehavior.latencyMs = latencyMs;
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
