// Unit tests for the Reports page's rules and words: which reports are one piece of work, what may
// be done with it, and what taking something down does. Run: npm test -w apps/web-admin
// The server's side is user_report_queue, resolve_user_report, apply_moderation_decision and
// do_cancel_meetup (supabase/migrations/20261222130100 and 20261222130200).
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { test } from 'node:test';

import { dict } from '../src/lib/i18n.ts';
import {
  CHILD_WAITS,
  SENT_UP,
  aboutText,
  findingTexts,
  goesToMeetSafety,
  groupReports,
  isUrgentFound,
  needsNote,
  refusalOf,
  removalOf,
  reportDecisions,
  sentByThem,
  showsAgain,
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

/** One piece of work with these reports: [reason, status, when it was sent to a super admin]. */
const workOf = (...reports) =>
  groupReports(
    reports.map(([reason, status = 'open', escalatedAt], i) =>
      report(`r${i}`, { caseId: 'x', reason, status, escalatedAt }),
    ),
  )[0];

test('every report about a child is taken by itself, and nothing is decided before the last one', () => {
  const untaken = workOf(['spam'], ['child_safety'], ['underage']);
  // Taking an ordinary one first would leave both of these unread.
  assert.equal(untaken.takeId, 'r1');
  assert.deepEqual(reportDecisions(untaken, 'meetup', true), ['take']);

  const oneTaken = workOf(['spam', 'reviewing'], ['child_safety', 'reviewing'], ['underage']);
  assert.equal(oneTaken.takeId, 'r2');
  assert.deepEqual(reportDecisions(oneTaken, 'meetup', true), ['take']);

  const allTaken = workOf(['spam'], ['child_safety', 'reviewing'], ['underage', 'reviewing']);
  assert.deepEqual(reportDecisions(allTaken, 'meetup', false), [
    'take', 'remove', 'dismiss', 'escalate',
  ]);
  // One alone may be decided without being taken first, as the server has it.
  assert.deepEqual(reportDecisions(workOf(['spam'], ['underage']), 'meetup', false), [
    'take', 'remove', 'dismiss', 'escalate',
  ]);
});

test('what was sent to a super admin is theirs alone, and is never late', () => {
  const [earlier, later] = [at(-2), at(-1)];
  const sent = workOf(['spam', 'reviewing', earlier], ['underage', 'reviewing', later]);
  assert.deepEqual(sent.escalatedAt, later);
  assert.deepEqual(reportDecisions(sent, 'meetup', false), []);
  assert.deepEqual(reportDecisions(sent, 'meetup', true), ['remove', 'dismiss']);

  // One more ordinary report changes nothing about that.
  const [joined] = [workOf(['spam', 'reviewing', earlier], ['hate'])];
  assert.deepEqual(joined.escalatedAt, earlier);
  assert.deepEqual(reportDecisions(joined, 'meetup', false), []);
});

test('a report about a child that comes after that is work again, for whoever is on duty', () => {
  const again = workOf(['underage', 'reviewing', at(-2)], ['child_safety']);
  assert.equal(again.escalatedAt, undefined);
  assert.equal(again.lead.id, 'r1');
  assert.equal(again.takeId, 'r1');
  // The rest is with a super admin, so everybody else can only send this one after it.
  assert.deepEqual(reportDecisions(again, 'meetup', false), ['take', 'escalate']);
  assert.deepEqual(reportDecisions(again, 'meetup', true), [
    'take', 'remove', 'dismiss', 'escalate',
  ]);
});

test('a refusal says whether another report has to be read, or a super admin has it', () => {
  const refusal = (code, details) => refusalOf({ code, details });
  assert.equal(refusal('ERR_ILLEGAL_TRANSITION', CHILD_WAITS), 'childWaits');
  assert.equal(refusal('ERR_PERMISSION_DENIED', SENT_UP), 'sentUp');
  assert.equal(refusal('ERR_ILLEGAL_TRANSITION'), 'moved');
  assert.equal(refusal('ERR_PERMISSION_DENIED', 'your own report'), undefined);
  assert.equal(refusal('ERR_NETWORK'), undefined);
});

test('only a meet-up upheld for child safety goes on to Meet safety', () => {
  const goes = (decision, more) =>
    goesToMeetSafety(report('a', { reason: 'child_safety', ...more }), decision);
  assert.equal(goes('remove'), true);
  assert.equal(goes('dealtWith', { reason: 'underage' }), true);
  assert.equal(goes('dismiss'), false);
  assert.equal(goes('escalate'), false);
  assert.equal(goes('remove', { reason: 'hate' }), false);
  assert.equal(goes('dealtWith', { kind: 'errand' }), false);
});

test('closing a report that hides somebody on Meet shows them again, unless Meet safety takes over', () => {
  const shows = (decision, more) =>
    showsAgain(report('a', { kind: 'errand', reason: 'underage', hidesSubject: true, ...more }), decision);
  for (const decision of ['remove', 'dealtWith', 'dismiss']) assert.equal(shows(decision), true, decision);
  for (const decision of ['take', 'escalate']) assert.equal(shows(decision), false, decision);
  // A stranger's report hides nobody, and an upheld meet-up's goes on in Meet safety.
  assert.equal(shows('dismiss', { hidesSubject: false }), false);
  assert.equal(shows('remove', { kind: 'meetup' }), false);
  assert.equal(shows('dealtWith', { kind: 'meetup' }), false);
  assert.equal(shows('dismiss', { kind: 'meetup' }), true);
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

const remove = (content, takenDown = false) => removalOf({ content, takenDown }, NOW);

test('removing an errand cancels it only while nobody has agreed to do it', () => {
  const { enums } = JSON.parse(
    readFileSync(new URL('../../../contracts/v1/enums.json', import.meta.url), 'utf8'),
  );
  const cancels = [];
  for (const status of enums.job_status) {
    const removal = remove({ kind: 'request', id: 'e', status });
    assert.ok(['errand', 'errandGoesOn', 'errandOver'].includes(removal), status);
    if (removal === 'errand') cancels.push(status);
  }
  // The very list in apply_moderation_decision.
  assert.deepEqual(cancels.sort(), ['draft', 'negotiating', 'offers_received', 'published']);
  for (const status of ['agreed', 'paid_held', 'in_progress', 'disputed']) {
    assert.equal(remove({ kind: 'request', id: 'e', status }), 'errandGoesOn', status);
  }
  for (const status of ['settled', 'closed', 'cancelled', 'expired']) {
    assert.equal(remove({ kind: 'request', id: 'e', status }), 'errandOver', status);
  }
});

test('removing a meet-up tells the people going only while it can still be gone to', () => {
  const meetup = (status, endsAt, more) => remove({ kind: 'meetup', status, endsAt, ...more });
  assert.equal(meetup('published', at(1)), 'meetup');
  // do_cancel_meetup tells them only when it ends after now.
  assert.equal(meetup('published', NOW), 'meetupOver');
  assert.equal(meetup('published', at(-1)), 'meetupOver');
  assert.equal(meetup('cancelled', at(1)), 'meetupOff');
  // It went with its host's account; only the copy the report kept is left.
  assert.equal(meetup('cancelled', at(1), { erased: true }), 'gone');
  assert.match(words.removal.meetup, /cancelled at once, and the people going are told/);
});

test('what staff took down before cannot come down again, whatever it was', () => {
  assert.equal(remove({ kind: 'meetup', status: 'cancelled', endsAt: at(1) }, true), 'takenDown');
  assert.equal(remove({ kind: 'message' }, true), 'takenDown');
});

test('removing the rest says what the server really does with it', () => {
  assert.equal(remove({ kind: 'message' }), 'message');
  assert.equal(remove({ kind: 'rating', stars: 1, tags: [] }), 'rating');
  assert.equal(remove({ kind: 'gone' }), 'gone');
  // apply_moderation_decision touches neither a name nor a kind it does not know.
  assert.equal(remove({ kind: 'profile' }), 'onlyMarked');
  assert.equal(remove({ kind: 'unknown' }), 'onlyMarked');
});

test('a report offers to remove something only when there is something to remove', () => {
  const offered = (removal) => reportDecisions(workOf(['spam', 'reviewing']), removal, false);
  for (const something of ['meetup', 'meetupOver', 'meetupOff']) {
    assert.deepEqual(offered(something), ['remove', 'dismiss', 'escalate'], something);
  }
  for (const nothing of [undefined, 'gone', 'onlyMarked', 'takenDown']) {
    assert.deepEqual(offered(nothing), ['dealtWith', 'dismiss', 'escalate'], nothing);
  }
});

test('a note is needed where nothing on the page shows why', () => {
  assert.deepEqual(['take', 'remove', 'dealtWith', 'dismiss', 'escalate'].filter(needsNote), [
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
  // The first time it came down they were told.
  assert.equal(toldOf({ source: 'report', authorId: 'them', takenDown: true }, true), 'nobody');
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

test('the server tells the two refusals apart in the very words the page looks for', (t) => {
  const bodies = [
    ...migrations.join('\n').matchAll(/FUNCTION public\.resolve_user_report\([\s\S]*?\$\$;/g),
  ];
  if (bodies.length === 0) return t.skip('its migration (20261222130100) is not merged here yet');
  const [newest] = bodies.at(-1);
  for (const detail of [CHILD_WAITS, SENT_UP]) {
    assert.ok(newest.includes(`DETAIL = '${detail}'`), detail);
  }
});

// ------------------------------------------------------------------------------------- demo data

test('the demo data shows a report and a found text in every state of the page', () => {
  const { reports, cases } = createUserReportsData(NOW);
  const all = Object.values(reports);
  const removals = new Set(
    Object.values(cases).map(({ content, status }) => remove(content, status === 'upheld')),
  );
  for (const removal of [
    'meetup', 'meetupOff', 'errand', 'errandGoesOn', 'message', 'rating', 'gone', 'takenDown',
  ]) {
    assert.ok(removals.has(removal), removal);
  }
  assert.ok(groupReports(all).some(({ takeFirst }) => takeFirst));
  assert.ok(groupReports(all).some(({ escalatedAt }) => escalatedAt));
  assert.ok(all.some(({ taken }) => taken));
  assert.ok(all.some(({ caseId, errand }) => !caseId && errand));
  assert.ok(all.some(({ caseId, errand }) => !caseId && !errand));
  assert.ok(all.some(({ reason }) => !dict.meetSafety.reasons[reason]));
  for (const { caseId } of all) assert.ok(caseId === undefined || cases[caseId], caseId);
  assert.ok(Object.values(cases).some(({ findings }) => findings.some((f) => f.inPlaceNote)));
});
