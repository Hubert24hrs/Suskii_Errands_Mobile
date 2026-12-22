// Unit tests for the Reports page's rules and words: which reports are one piece of work, what may
// be done with it, and what taking something down does. Run: npm test -w apps/web-admin
// The server's side is user_report_queue, resolve_user_report, apply_moderation_decision and
// do_cancel_meetup (supabase/migrations/20261222130100 and 20261222130200).
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { test } from 'node:test';

import { dict } from '../src/lib/i18n.ts';
import {
  aboutText,
  findingTexts,
  groupReports,
  isUrgentFound,
  needsNote,
  removalOf,
  reportDecisions,
  sentByThem,
  sortFound,
  toldOf,
} from '../src/lib/userReports.ts';
import { PERMISSIONS } from '../src/mocks/repos/permissions.ts';
import { createUserReportsData } from '../src/mocks/userReportsData.ts';

const words = dict.userReports;
const NOW = new Date('2026-12-22T12:00:00Z');
const at = (hours) => new Date(NOW.getTime() + hours * 3_600_000);

const report = (id, more = {}) => ({
  id,
  kind: 'meetup',
  status: 'open',
  reason: 'spam',
  createdAt: at(-3),
  dueAt: at(21),
  urgent: false,
  ...more,
});

// ------------------------------------------------------------------------- one piece of work

test('reports about the same meet-up are one piece of work, in the order the server gave', () => {
  const works = groupReports([
    report('a', { caseId: 'case-1' }),
    report('b', { kind: 'errand' }),
    report('c', { caseId: 'case-1' }),
    report('d', { caseId: 'case-2' }),
  ]);
  assert.deepEqual(
    works.map(({ key, reports }) => [key, reports.map(({ id }) => id)]),
    [['case-1', ['a', 'c']], ['b', ['b']], ['case-2', ['d']]],
  );
});

test('a child safety report gives the piece of work its name, wherever it stands', () => {
  for (const reason of ['child_safety', 'underage']) {
    const [work] = groupReports([
      report('spam', { caseId: 'x', urgent: true }),
      report('child', { caseId: 'x', urgent: true, reason }),
    ]);
    assert.equal(work.lead.id, 'child');
  }
  const [plain] = groupReports([report('one', { caseId: 'x' }), report('two', { caseId: 'x' })]);
  assert.equal(plain.lead.id, 'one');
});

test('it can be taken while any of its reports is open, through one the server lets you take', () => {
  const take = (...statuses) =>
    groupReports(statuses.map((status, i) => report(`r${i}`, { caseId: 'x', status })))[0].takeId;
  assert.equal(take('open', 'open'), 'r0');
  // "reviewing" of a report that is taken is refused, so the open one is asked for.
  assert.equal(take('reviewing', 'open'), 'r1');
  assert.equal(take('reviewing', 'reviewing'), undefined);
});

test('nobody decides work with a report they sent in it', () => {
  const reports = [report('a', { reporterId: 'them' }), report('b', { reporterId: 'me' })];
  assert.equal(sentByThem(reports, 'me'), true);
  assert.equal(sentByThem(reports, 'somebody'), false);
  // A report whose sender was deleted is nobody's.
  assert.equal(sentByThem([report('a')], 'me'), false);
});

test('what a report is about is said in one line, with people’s own words left alone', () => {
  const about = (more) => aboutText(report('a', more), words.reports.about);
  assert.equal(about({ meetup: { title: 'Quiz night' } }), 'Meet-up: Quiz night');
  // "$&" would put the pattern back in if the title were a plain replacement.
  assert.equal(about({ meetup: { title: 'Win $& and $1' } }), 'Meet-up: Win $& and $1');
  assert.equal(about({}), 'A meet-up that was deleted');
  assert.equal(
    about({ kind: 'errand', errand: { id: 'e', text: 'Buy $$ rice', status: 'agreed' } }),
    'Errand: Buy $$ rice',
  );
  assert.equal(about({ kind: 'errand', errand: { id: 'e', status: 'draft' } }), 'An errand');
  assert.equal(about({ kind: 'errand' }), 'A person');
});

// --------------------------------------------------------------------------- what the filter found

const finding = (more) => ({ inPlaceNote: false, ...more });
const why = (...findings) => findingTexts(findings, words.why, (code) => `Reported: ${code}`);

test('each thing the filter found is said once, and something new still says to look', () => {
  assert.deepEqual(
    why(
      finding({ rule: 'cash_courier', category: 'restricted_item' }),
      finding({ rule: 'cash_courier', category: 'restricted_item', inPlaceNote: true }),
      finding({ rule: 'contact_in_text', category: 'pii_exposure' }),
    ),
    ['Carrying cash for somebody', 'A phone number or an email address'],
  );
  // A rule added for a country later has no words of its own yet, only its category's.
  assert.deepEqual(why(finding({ rule: 'new_rule', category: 'restricted_item' })), [
    'Something we do not allow',
  ]);
  assert.deepEqual(why(finding({ category: 'something_new' })), [words.why.categories.unknown]);
  assert.deepEqual(why(), [words.why.categories.unknown]);
  assert.deepEqual(why(finding({ reason: 'spam' })), ['Reported: spam']);
});

test('what may be about a child comes first, then the oldest', () => {
  const item = (caseId, hours, findings = []) => ({ caseId, createdAt: at(hours), findings });
  const items = [
    item('new', -1),
    item('old', -9),
    item('child', -2, [finding({ reason: 'child_safety' })]),
    item('underage', -3, [finding({ category: 'underage' })]),
  ];
  assert.deepEqual(sortFound(items).map(({ caseId }) => caseId), [
    'underage', 'child', 'old', 'new',
  ]);
  assert.equal(isUrgentFound(items[0]), false);
});

// ------------------------------------------------------------------------------ what "Remove" does

test('removing an errand cancels it only while nobody has agreed to do it', () => {
  const { enums } = JSON.parse(
    readFileSync(new URL('../../../contracts/v1/enums.json', import.meta.url), 'utf8'),
  );
  const cancels = [];
  for (const status of enums.job_status) {
    const removal = removalOf({ kind: 'request', id: 'e', status }, NOW);
    assert.ok(['errand', 'errandGoesOn', 'errandOver'].includes(removal), status);
    if (removal === 'errand') cancels.push(status);
  }
  // The very list in apply_moderation_decision.
  assert.deepEqual(cancels.sort(), ['draft', 'negotiating', 'offers_received', 'published']);
  for (const status of ['agreed', 'paid_held', 'in_progress', 'disputed']) {
    assert.equal(removalOf({ kind: 'request', id: 'e', status }, NOW), 'errandGoesOn', status);
  }
  for (const status of ['settled', 'closed', 'cancelled', 'expired']) {
    assert.equal(removalOf({ kind: 'request', id: 'e', status }, NOW), 'errandOver', status);
  }
});

test('removing a meet-up tells the people going only while it can still be gone to', () => {
  const meetup = (status, endsAt) => removalOf({ kind: 'meetup', status, endsAt }, NOW);
  assert.equal(meetup('published', at(1)), 'meetup');
  // do_cancel_meetup tells them only when it ends after now.
  assert.equal(meetup('published', NOW), 'meetupOver');
  assert.equal(meetup('published', at(-1)), 'meetupOver');
  assert.equal(meetup('cancelled', at(1)), 'meetupOff');
  assert.match(words.removal.meetup, /cancelled at once, and the people going are told/);
});

test('removing the rest says what the server really does with it', () => {
  assert.equal(removalOf({ kind: 'message' }, NOW), 'message');
  assert.equal(removalOf({ kind: 'rating', stars: 1, tags: [] }, NOW), 'rating');
  assert.equal(removalOf({ kind: 'gone' }, NOW), 'gone');
  // apply_moderation_decision touches neither a name nor a kind it does not know.
  assert.equal(removalOf({ kind: 'profile' }, NOW), 'onlyMarked');
  assert.equal(removalOf({ kind: 'unknown' }, NOW), 'onlyMarked');
});

test('a report offers to remove something only when there is something to remove', () => {
  assert.deepEqual(reportDecisions('meetup', true), ['take', 'remove', 'dismiss']);
  assert.deepEqual(reportDecisions('meetupOff', false), ['remove', 'dismiss']);
  for (const nothing of [undefined, 'gone', 'onlyMarked']) {
    assert.deepEqual(reportDecisions(nothing, true), ['take', 'dealtWith', 'dismiss']);
  }
});

test('a note is needed where nothing on the page shows why', () => {
  assert.deepEqual(['take', 'remove', 'dealtWith', 'dismiss'].filter(needsNote), [
    'dealtWith', 'dismiss',
  ]);
});

test('who wrote it hears of it, but never that it was reported', () => {
  const told = (source, takeDown) => toldOf({ source, authorId: 'them' }, takeDown);
  assert.equal(told('rules', true), 'removed');
  assert.equal(told('report', true), 'removed');
  assert.equal(told('rules', false), 'mayStay');
  assert.equal(told('model', false), 'mayStay');
  assert.equal(told('report', false), 'nobody');
  assert.equal(toldOf({ source: 'rules' }, true), 'deleted');
  assert.doesNotMatch(words.told.removed + words.told.mayStay, /report/i);
});

// ----------------------------------------------------------------------------------------- words

const root = new URL('../../../', import.meta.url);
const read = (path) => readFileSync(new URL(path, root), 'utf8');
const migrations = readdirSync(new URL('supabase/migrations/', root))
  .filter((name) => name.endsWith('.sql'))
  .sort()
  .map((name) => read(`supabase/migrations/${name}`));

test('every rule of the filter has words', () => {
  const sql = [...migrations, read('supabase/seed/01_reference.sql')].join('\n');
  const items = [...sql.matchAll(/INSERT INTO public\.prohibited_items[\s\S]*?;/g)].flatMap(
    ([insert]) =>
      [...insert.matchAll(/\(\s*(?:NULL|'[A-Z]{2}'),\s*'([a-z0-9_]+)'/g)].map(([, key]) => key),
  );
  const patterns = [...sql.matchAll(/'category', '\w+', 'rule_key', '(\w+)'/g)].map(([, key]) => key);
  assert.ok(items.length >= 23 && patterns.includes('contact_in_text'), 'the rules were not found');
  const without = [...new Set([...items, ...patterns])].filter((key) => !words.why.rules[key]);
  assert.deepEqual(without, []);
});

test('every kind of content and every quick word of a rating has words', () => {
  const sql = migrations.join('\n');
  const [, check] = /'(ratingTag\w+', 'ratingTag[\s\S]*?)\]\)\)/.exec(sql);
  const tags = [...`'${check}`.matchAll(/'(ratingTag\w+)'/g)].map(([, tag]) => tag);
  assert.deepEqual(Object.keys(words.what.tagWords).sort(), tags.sort());
  for (const kind of ['request', 'message', 'rating', 'meetup', 'profile']) {
    assert.ok(words.kinds[kind], kind);
  }
});

test('the words never call an account or content by a code, and use no dash as punctuation', () => {
  const texts = [];
  const walk = (value) => {
    if (typeof value === 'string') texts.push(value);
    else for (const inner of Object.values(value)) walk(inner);
  };
  walk(words);
  for (const text of texts) {
    assert.doesNotMatch(text, /[–—]| - |_/, text);
    assert.doesNotMatch(text, /escrow/i, text);
  }
});

// ----------------------------------------------------------------------------- the server's answers

const { functions: catalogue } = JSON.parse(read('contracts/v1/rpc-catalog/index.json'));
const functions = new Map(catalogue.map((f) => [f.name, f]));
/** In the contract from the day the meet-up reports migration (20261222130100) is merged. */
const COMING = {
  user_report_queue: ['ERR_PERMISSION_DENIED'],
  moderation_case_detail: ['ERR_MODERATION_CASE_NOT_FOUND', 'ERR_PERMISSION_DENIED'],
  resolve_user_report: [
    'ERR_ILLEGAL_TRANSITION', 'ERR_INVALID_ARGUMENT', 'ERR_PERMISSION_DENIED',
    'ERR_REPORT_NOT_FOUND',
  ],
};

test('the page is open to exactly the roles the functions behind it answer', () => {
  for (const [action, names] of [
    ['reports.read', ['user_report_queue', 'moderation_queue', 'moderation_case_detail']],
    ['reports.act', ['resolve_user_report', 'decide_moderation_case']],
  ]) {
    for (const name of names) {
      const fn = functions.get(name);
      if (!fn && COMING[name]) continue;
      // A country admin passes as a support agent inside its countries (private.has_admin_role).
      assert.deepEqual(
        [...PERMISSIONS[action]].sort(),
        [...fn.requires.admin_roles, 'country_admin'].sort(),
        name,
      );
    }
  }
});

test('every refusal has words', () => {
  const codes = Object.entries(COMING).flatMap(
    ([name, errors]) => functions.get(name)?.errors ?? errors,
  );
  codes.push(...functions.get('decide_moderation_case').errors);
  for (const code of new Set(codes)) assert.ok(dict.errors[code], code);
});

// ------------------------------------------------------------------------------------- demo data

test('the demo data shows a report and a found text in every state of the page', () => {
  const { reports, cases } = createUserReportsData(NOW);
  const all = Object.values(reports);
  const removals = new Set(Object.values(cases).map(({ content }) => removalOf(content, NOW)));
  for (const removal of ['meetup', 'meetupOff', 'errand', 'errandGoesOn', 'message', 'rating', 'gone']) {
    assert.ok(removals.has(removal), removal);
  }
  assert.ok(all.some(({ reason }) => reason === 'child_safety'));
  assert.ok(all.some(({ status }) => status === 'reviewing'));
  assert.ok(all.some(({ caseId, errand }) => !caseId && errand));
  assert.ok(all.some(({ caseId, errand }) => !caseId && !errand));
  assert.ok(all.some(({ reason }) => !dict.meetSafety.reasons[reason]));
  for (const { caseId } of all) assert.ok(caseId === undefined || cases[caseId], caseId);
  assert.ok(Object.values(cases).some(({ findings }) => findings.some((f) => f.inPlaceNote)));
});
