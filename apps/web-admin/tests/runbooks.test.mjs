// The console sends staff to runbooks by number. Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { test } from 'node:test';

import { dict } from '../src/lib/i18n.ts';

const folder = new URL('../../../docs/runbooks/', import.meta.url);
const runbooks = readdirSync(folder);

function runbook(id) {
  const file = runbooks.find((name) => name.startsWith(`${id}-`));
  return readFileSync(new URL(file, folder), 'utf8').replaceAll('\r\n', '\n');
}

/** The anchor GitHub gives a heading. */
function anchor(heading) {
  return heading.toLowerCase().replaceAll(/[^\p{L}\p{N} _-]/gu, '').replaceAll(' ', '-');
}

/** One section of a runbook, from its heading to the next one of the same level. */
function section(id, heading, level = '##') {
  const text = runbook(id);
  const start = text.indexOf(`\n${level} ${heading}\n`);
  assert.ok(start >= 0, `${id} has no section "${heading}"`);
  const end = text.indexOf(`\n${level} `, start + 1);
  return text.slice(start, end < 0 ? undefined : end);
}

/** RB-08's lettered lines for release day, in order. `at` finds one by its words. */
function releaseOrder() {
  const lines = section('RB-08', 'Phase B: release day', '###')
    .split('\n\n')
    .find((part) => part.startsWith('- **a. '))
    .split(/\n(?=- \*\*[a-z]\. )/)
    .map((line) => line.replaceAll(/\s+/g, ' '));
  const at = (words) => {
    const place = lines.findIndex((line) => words.test(line));
    assert.ok(place >= 0, `${words} is not in the order`);
    return place;
  };
  return { lines, at };
}

/** Every string in the dictionary, with its path. */
function strings(node, path = '') {
  if (typeof node === 'string') return [[path, node]];
  return Object.entries(node).flatMap(([key, value]) => strings(value, `${path}.${key}`));
}

test('every runbook the console names exists', () => {
  const named = strings(dict).flatMap(([path, text]) =>
    [...text.matchAll(/RB-\d\d/g)].map(([id]) => [path, id]),
  );
  assert.ok(named.length > 0);
  for (const [path, id] of named) {
    assert.ok(runbooks.some((file) => file.startsWith(`${id}-`)), `${path} names ${id}`);
  }
});

test('somebody locked out is told whom to ask and where the steps are', () => {
  assert.match(dict.auth.lockedOut, /password/);
  assert.match(dict.auth.lockedOut, /authenticator/);
  // The steps need the SQL editor, which a super admin's console does not have.
  assert.match(dict.auth.lockedOut, /the owner, or whoever holds the Supabase dashboard, to follow runbook RB-01/);
});

test('RB-01 has the steps the lock-out screen sends people to', () => {
  const steps = section('RB-01', 'A member of staff is locked out');
  assert.match(steps, /auth\.mfa_factors/, 'the lost authenticator');
  assert.match(steps, /Forgot password/, 'the forgotten password');
  assert.match(steps, /belongs to the owner,\s+or to whoever holds the Supabase dashboard/, 'who takes them');
});

test('RB-01 says how somebody who is banned still gets the money they earned', () => {
  // They can withdraw it or correct their account only until the ban, so that is asked first.
  assert.match(
    section('RB-01', 'Stopping an account'),
    /`balance_outstanding` \|[^\n]*first ask them to withdraw it[^\n]*\(#their-money-after-a-ban\)/,
  );
  const money = section('RB-01', 'Their money, after a ban', '###').replaceAll(/\s+/g, ' ');
  for (const kind of ['they have a checked payout account', 'no checked account', 'A tip']) {
    assert.ok(money.includes(kind), kind);
  }
  // Asked for in their place, by one person and approved by another, in the ordinary queue.
  assert.match(money, /'awaiting_approval'/);
  assert.match(money, /INSERT INTO public\.approvals/);
  assert.ok(money.includes(`*${dict.dashboard.waiting.withdrawals}*`), 'where it is approved');
  assert.match(money, /whoever asked cannot approve it/);
});

test('RB-01 says how to stop an account, which signing somebody out does not do', () => {
  assert.match(dict.directory.signOut.limits, /RB-01/);
  const steps = section('RB-01', 'Stopping an account');
  assert.match(steps, /banned_until/);
  assert.match(steps, /Sign out everywhere/);
});

test('release day: the alarms leave the old backend when nobody is in an errand there', () => {
  const { lines, at } = releaseOrder();
  assert.deepEqual(
    lines.map((line) => line[4]),
    [...'abcdefghijklm'].slice(0, lines.length),
    'the runbook refers to these lines by their letter',
  );
  const alarms = at(/The alarms watch production/);
  assert.ok(at(/Phase A on the old backend/) < alarms);
  assert.match(lines[alarms], /Phase A has run and step 1 returns no row/);
  const publish = at(/Publish the app/);
  assert.ok(alarms < at(/Meet opens to everyone/) && at(/Meet opens to everyone/) < publish);
  assert.match(lines[publish], /step 1/, 'looked at once more');
  assert.ok(publish < at(/The old backend asks for the update/), 'and only once there is one');
});

test('opening Meet names every one of its switches, for every country, in one step', () => {
  const migrations = new URL('../../../supabase/migrations/', import.meta.url);
  const seeds = readdirSync(migrations)
    .map((file) => readFileSync(new URL(file, migrations), 'utf8'))
    .flatMap((sql) => [...sql.matchAll(/\('(meet\.[a-z0-9_]+)',\s+NULL,\s+(?:true|false),/g)])
    .map(([, key]) => key);
  const switches = [...new Set(seeds)];
  assert.ok(switches.includes('meet.v5') && switches.length >= 7, String(switches));
  const everybody = section('RB-08', 'Opening Suskii Meet to everyone', '###');
  const testers = section('RB-17', '8. Testers and rollout');
  for (const key of switches) {
    assert.ok(everybody.includes(`'${key}'`), `RB-08 opens Meet without ${key}`);
    assert.ok(testers.includes(`'${key}'`), `RB-17 lets testers in without ${key}`);
  }
  assert.match(everybody, /'part still off'/, 'the last look finds a part that is off');
  assert.match(everybody, /payload = '\{\}'/, 'or only testers get in');
  assert.doesNotMatch(testers, /for NG|then 25/, 'no country of its own, and no percentages (OD-82)');
});

test('opening Nigeria alone names every text that says Suskii is open in both countries', () => {
  const steps = section('RB-08', 'Rwanda on the day', '###');
  const root = new URL('../../../', import.meta.url);
  const named = [
    'apps/web-marketing/src/content/',
    'apps/web-marketing/src/lib/i18n/',
    'apps/mobile/fastlane/metadata/android/en-US/',
    'supabase/functions/concierge/',
  ].flatMap((place) =>
    readdirSync(new URL(place, root), { recursive: true, withFileTypes: true })
      .filter((entry) => entry.isFile() && !/_test\.|cases\.json$/.test(entry.name))
      .filter((entry) =>
        /Nigeria (?:and|or) Rwanda/.test(readFileSync(`${entry.parentPath}/${entry.name}`, 'utf8')),
      )
      .map((entry) => entry.name),
  );
  assert.ok(named.includes('terms-of-service.ts'), String(named));
  for (const file of named) assert.ok(steps.includes(file), `${file} is not in the list`);
});

test('trip sharing goes on after its page, the words about it and its address, in that order', () => {
  const row = section('RB-08', 'The things the gap check cannot see')
    .split('\n')
    .find((line) => line.startsWith('| Trip sharing'));
  const steps = [/`\/en\/trip` on/, /privacy policy says/, /trip_share_base_url/, /`trip_share` switch on/];
  const places = steps.map((words) => row.search(words));
  assert.ok(places[0] >= 0 && places.every((at, i) => i === 0 || at > places[i - 1]), String(places));
  assert.doesNotMatch(row, /does not exist|terms of service/, 'as it was before the page was built');
});

test("the store document's steps keep the order of the release", () => {
  const file = new URL('../../../docs/store/play-console-meet-declarations.md', import.meta.url);
  const text = readFileSync(file, 'utf8').replaceAll('\r\n', '\n');
  const steps = text.slice(text.indexOf('\n## Owner steps, in order\n')).split(/\n(?=\d+\. )/).slice(1);
  const alarms = steps.findIndex((step) => /alarms watch\s+production/.test(step));
  // RB-08: everything goes to Google at line b, and the alarms move on the day of Publish, line e.
  assert.ok(alarms > steps.findIndex((step) => step.includes('Send these changes for review')));
  // The two declarations that rest on the alarm name the step that makes them true.
  const number = steps[alarms].split('.')[0];
  assert.equal(text.match(new RegExp(`assum\\w+ Owner steps 3 and ${number}\\b`, 'g'))?.length, 2);
});

test("Meet's checklist asks for nothing a new test account cannot do", () => {
  // Posting a photo status needs the blue tick first (ERR_MEET_VERIFICATION_REQUIRED).
  const checklist = section('RB-08', 'Opening Suskii Meet to everyone', '###');
  assert.doesNotMatch(checklist, /and one photo status/);
  assert.match(checklist, /One photo is enough/);
});

/** What the runbooks say to run a site on one's own computer, and the address it then has. */
function assertRunsLocally(steps, site) {
  const file = new URL(`../../${site}/package.json`, import.meta.url);
  const { scripts } = JSON.parse(readFileSync(file, 'utf8'));
  assert.ok(steps.includes(`npm run dev -w apps/${site}`), `how to run ${site}`);
  assert.ok(steps.includes(`localhost:${/--port (\d+)/.exec(scripts.dev)[1]}`), `where ${site} is`);
}

test('release day: somebody watches the old backend once the deployed console does not', () => {
  const { lines, at } = releaseOrder();
  assert.match(lines[at(/the staff console are deployed/)], /\(#who-watches-the-old-backend\)/);
  const watch = section('RB-08', 'Who watches the old backend', '###');
  assertRunsLocally(watch, 'web-admin');
  // When that console does not open: who needs help, and what stops the alarm.
  assert.match(watch, /FROM public\.sos_incidents/);
  assert.match(watch, /SET status = 'acknowledged'/);
  assert.match(section('RB-06', 'Read this first'), /Who watches the old\s+backend/);
});

test('release day: every alarm Terraform adds or takes away is named', () => {
  const file = new URL('../../infra/terraform/modules/environment/alarms.tf', folder);
  const alarms = [
    ...readFileSync(file, 'utf8').matchAll(/"google_monitoring_uptime_check_config" "(\w+)_alarm"/g),
  ].map(([, name]) => name);
  assert.ok(alarms.length >= 3);
  const steps = section('RB-08', 'Phase B: release day', '###').replaceAll(/\s+/g, ' ');
  for (const place of [
    /answers 400 to the ([^.]*?) alarms/,
    /a check and a policy added for each of the ([^.]*?) alarms/,
    /destroys the \w+ checks of the ([^.]*?) alarms/,
  ]) {
    const [, named] = steps.match(place);
    for (const alarm of alarms) assert.ok(named.includes(alarm), `${alarm}: ${place}`);
  }
});

test('release day: the words the owner approved are on the pages, with one date on all four places', () => {
  const { lines, at } = releaseOrder();
  const [, link] = lines[at(/the staff console are deployed/)].match(/\(\.\.\/HANDOVER\.md#([^)]+)\)/);
  const handover = readFileSync(new URL('../HANDOVER.md', folder), 'utf8').replaceAll('\r\n', '\n');
  // The link has to open what it names, so it is found by its anchor.
  const approved = handover
    .split('\n### ')
    .find((part) => anchor(part.slice(0, part.indexOf('\n'))) === link);
  assert.ok(approved, `HANDOVER has no heading #${link}`);
  assert.match(approved, /The four dates .* are the day the pages go up/s);
  const page = (name) =>
    readFileSync(new URL(`../../web-marketing/src/content/${name}.ts`, import.meta.url), 'utf8');
  const policy = page('privacy-policy');
  const terms = page('terms-of-service');
  for (const words of [
    'or the address you type goes through our server',
    'are cancelled at once and the people going are told',
    'Anyone you give a trip link to',
    'only closes Suskii Meet for that account for 30 days',
  ]) {
    assert.ok(policy.includes(words), `the policy says "${words}"`);
  }
  assert.ok(terms.includes('17.1 You can share your referral code'));
  const dates = [...`${policy}${terms}`.matchAll(/_DATE = '([^']+)';/g)].map(([, day]) => day);
  assert.equal(dates.length, 4);
  assert.equal(new Set(dates).size, 1, String(dates));
});

test("release day: Meet's checklist does not wait for a line that waits for Meet", () => {
  const { lines, at } = releaseOrder();
  assert.match(lines[at(/One real errand in each open country/)], /items 2 to 5 of \[Meet's checklist\]/);
  // One of them needs the customer website, which reaches production only after Meet has opened.
  assert.ok(at(/Meet opens to everyone/) < at(/move the customer website to production/));
  assertRunsLocally(section('RB-08', 'Opening Suskii Meet to everyone', '###'), 'web-customer');
});

test('every queue on the overview is in the daily look, by the name on its card', () => {
  const look = section('RB-01', 'The queues, every day');
  const cards = Object.entries(dict.dashboard.waiting).filter(
    ([key]) => key !== 'title' && !key.endsWith('Hint'),
  );
  assert.ok(cards.length >= 6);
  for (const [, card] of cards) {
    assert.ok(look.includes(`| ${card} |`), `"${card}" is not in RB-01's daily look`);
  }
});

/** The paragraph of a section that starts with these words, on one line. */
function paragraph(text, start) {
  const found = text.split('\n\n').map((part) => part.trim().replaceAll(/\s+/g, ' '));
  const one = found.find((part) => part.startsWith(start));
  assert.ok(one, `nothing starts with "${start}"`);
  return one;
}

test('somebody opens the page of the selfies every day, also when its card shows 0', () => {
  // The card leaves out whoever is suspended or was turned away from Meet, and the page lists them.
  const page = dict.nav.meetVerification;
  const look = paragraph(section('RB-01', 'The queues, every day'), `**${page}**`);
  assert.match(look, /also when its card shows 0/);
  assert.match(look, /Decide those like any other/);

  const more = paragraph(section('RB-17', '1. Queues and service levels'), '**The page can list more');
  assert.match(more, /open the page every day, also when the card shows 0 \(RB-01, \*The queues, every day\*\)/);
  assert.match(more, /a selfie is deleted 30 days after its decision/);
});

test('RB-17 says what ends the alarm when the only person who decides selfies sent one', () => {
  const own = paragraph(section('RB-17', '1. Queues and service levels'), '**Nobody decides their own selfie');
  assert.match(own, /the alarm counts it/);
  assert.match(own, /until a second person has one of the three roles and decides it/);
  assert.match(own, /delete their Meet profile/);
});

test('RB-13 says which switches the app and the website read, and which nothing reads', () => {
  const read = (path) => readFileSync(new URL(`../../../${path}`, import.meta.url), 'utf8');
  const app = read('apps/mobile/lib/app/feature_switches.dart');
  const website = read('apps/web-customer/src/lib/featureSwitches.ts');
  const appReads = [...app.matchAll(/featureFlags\['([^']+)'\]/g)].map(([, key]) => key);
  const websiteReads = [
    ...website.match(/export type FeatureSwitch =([^;]+);/)[1].matchAll(/'([^']+)'/g),
  ].map(([, key]) => key);
  assert.ok(appReads.length > 0 && websiteReads.length > 0);

  const head = runbook('RB-13').split('\n## ')[0];
  const listed = (from, to) => {
    const part = head.slice(head.indexOf(from), head.indexOf(to, head.indexOf(from)));
    return [...part.matchAll(/`([^`]+)`/g)].map(([, key]) => key);
  };
  const hides = listed('five switches hide what they name:', '(*Known switches*');
  const nothing = listed('Three switches change nothing on any device yet:', '**Nor');
  assert.equal(hides.length, 5);
  assert.equal(nothing.length, 3);
  for (const key of [...appReads, ...websiteReads]) {
    assert.ok(hides.includes(key), `${key} hides something on a device`);
    assert.ok(!nothing.includes(key), `${key} does something on a device`);
  }
});

test('RB-05 names the way back from an approval by the words on the page', () => {
  const text = paragraph(runbook('RB-05'), '**An approval can be taken back**');
  const { takeBack, tabs } = dict.verification;
  for (const words of [dict.nav.verification, tabs.decided, takeBack.cta]) assert.ok(text.includes(words), words);
  // What the dialog promises about money is true from this migration on, and its function is newer.
  const migrations = readdirSync(new URL('../../../supabase/migrations/', import.meta.url)).sort();
  const at = (words) => migrations.findIndex((file) => file.includes(words));
  assert.ok(at(text.match(/`(\d{14})`/)[1]) >= 0);
  assert.ok(at('pay_only_an_active_provider') < at('approval_taken_back'));
});

test('the copies of personal data have a weekly step, as their card says', () => {
  assert.match(dict.dashboard.waiting.exportsHint, /weekly step in the runbooks/);
  assert.match(
    section('RB-01', 'Copies of personal data, every week'),
    /private\.collect_personal_data/,
  );
});
