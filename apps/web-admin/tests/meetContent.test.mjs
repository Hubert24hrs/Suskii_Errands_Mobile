// Unit tests for the Content waiting tab's rules: why something is there, and what allowing or
// removing it does. Run: npm test -w apps/web-admin
// The server's side is private.meet_case_decided, private.meet_apply_photo_decision and
// admin_meet_decide_case (supabase/migrations/20261126120300_meet_v5_safety.sql and later).
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { test } from 'node:test';

import { dict } from '../src/lib/i18n.ts';
import {
  aboutThePerson,
  decidedHere,
  effectOf,
  hidesTheirProfile,
  isUrgentItem,
  needsPhotoReason,
  opensUrgentReport,
  seenByThem,
  waitingReasons,
} from '../src/lib/meetContent.ts';
import { MEET_PHOTO_REASONS } from '../src/mocks/types.ts';

const words = dict.meetSafety.content;
const item = (more = {}) => ({
  kind: 'meet_photo',
  labels: ['photo'],
  photoCheck: undefined,
  firstPhoto: false,
  visibility: 'hidden',
  openReports: 0,
  picturePaths: ['p/p/1.jpg', 'p/pt/1.jpg'],
  ...more,
});
const why = (more) => waitingReasons(item(more), words.why, dict.meetSafety.reasons);

// ------------------------------------------------------------------------------- why it is here

test('a flagged photo says what Google found, each thing once', () => {
  const flagged = (found, smallCopyOnly = false) =>
    why({ photoCheck: { result: 'flagged', found, smallCopyOnly } });
  assert.deepEqual(flagged(['adult']), ["Google's check found possible nudity"]);
  assert.deepEqual(flagged(['violence', 'racy']), [
    "Google's check found possible violence",
    "Google's check found it very revealing",
  ]);
  assert.deepEqual(flagged(['violence'], true), [
    "Google's check found possible violence",
    'What it found is in the small copy, so look at that one too',
  ]);
  // Found something, and a word for it does not exist yet.
  assert.deepEqual(flagged(['medical']), ["Google's check found something in it"]);
  assert.deepEqual(flagged([]), ["Google's check found something in it"]);
});

test('a photo the check could not read says so, and to look carefully', () => {
  assert.deepEqual(why({ photoCheck: { result: 'unavailable', found: [], smallCopyOnly: false } }), [
    'Not checked automatically: look carefully',
  ]);
});

test('a photo without a check result never says that Google looked at it', () => {
  // Where a person looks at every photo, nothing says whether the check ran.
  assert.deepEqual(why({}), ['A new photo']);
  assert.deepEqual(why({ firstPhoto: true }), [
    'A new photo',
    'Their first photo: nobody sees them on Meet before one is allowed',
  ]);
});

test('words our filter held say what it saw in them', () => {
  assert.deepEqual(why({ kind: 'meet_prompt', labels: ['solicitation', 'text'] }), [
    'Looks like asking for money or gifts',
  ]);
  assert.deepEqual(why({ kind: 'meet_message', labels: ['hold', 'underage'] }), [
    'Sounds like somebody under 18',
  ]);
  // A photo status whose words were held as well has both.
  assert.deepEqual(why({ kind: 'meet_status', labels: ['contact', 'photo', 'text'] }), [
    'Looks like a way to reach them outside Meet',
  ]);
});

test('content whose report is closed says what it was reported for, in the reporter\'s words', () => {
  assert.deepEqual(why({ kind: 'meet_message', labels: ['harassment', 'report'] }), [
    'Reported for: Harassment',
  ]);
  // The same word from our filter, with nobody reporting it.
  assert.deepEqual(why({ kind: 'meet_message', labels: ['harassment', 'hold'] }), ['Insults or threats']);
});

test('a count says what was counted, without the filter\'s word for it beside it', () => {
  assert.deepEqual(why({ kind: 'meet_profile', labels: ['money_reports', 'risk', 'solicitation'] }), [
    '2 or more people reported them for asking for money in 30 days',
  ]);
});

test('nothing on the screen is ever a code', () => {
  const codes = [
    'hold', 'text', 'strikes', 'risk', 'contact', 'solicitation', 'sexual', 'underage', 'scam',
    'harassment', 'platform', 'solicitation_strikes', 'money_reports', 'report_abuse', 'brand_new',
  ];
  for (const code of codes) {
    const lines = why({ kind: 'meet_profile', labels: [code] });
    assert.ok(lines.length > 0, code);
    for (const line of lines) assert.doesNotMatch(line, /_|\{|^[a-z]/, `${code}: ${line}`);
  }
  assert.deepEqual(why({ kind: 'meet_message', labels: ['hold'] }), [words.why.unknown]);
});

test('somebody who may be under 18 is urgent, and reported content is left to its report', () => {
  assert.equal(isUrgentItem({ priority: 1 }), true);
  assert.equal(isUrgentItem({ priority: 3 }), false);
  assert.equal(decidedHere(item({ openReports: 0 })), true);
  assert.equal(decidedHere(item({ openReports: 2 })), false);
});

// ---------------------------------------------------------------------------- what a decision does

test('a count of strikes is about the person, and closing it changes nothing', () => {
  for (const labels of [['contact', 'strikes'], ['report_abuse', 'risk']]) {
    const counted = item({ kind: 'meet_profile', labels, visibility: 'shown', picturePaths: [] });
    assert.equal(aboutThePerson(counted), true);
    for (const decision of ['allow', 'remove']) {
      assert.equal(effectOf(counted, decision), 'nothing');
      assert.equal(seenByThem(counted, decision), 'nothing');
    }
  }
  // Their words were held as well, so there is something to decide.
  assert.equal(aboutThePerson(item({ kind: 'meet_profile', labels: ['strikes', 'text'] })), false);
});

/** Our filter held it for something else, and somebody's report about a child was dismissed. */
const reportDismissed = { labels: ['contact', 'report', 'text', 'underage'], held: false };

test('what becomes of it follows from whether anybody can see it now', () => {
  const child = { priority: 1, labels: ['text', 'underage'], visibility: 'hidden' };
  const profileNow = { profile: { kind: 'profile' }, picturePaths: [] };
  const held = true;
  const cases = [
    [{ kind: 'meet_photo', visibility: 'hidden' }, 'shows', 'neverShown'],
    [{ kind: 'meet_photo', visibility: 'shown' }, 'stays', 'comesDown'],
    [{ kind: 'meet_status', visibility: 'hidden' }, 'showsStatus', 'neverShown'],
    [{ kind: 'meet_message', labels: ['hold', 'sexual'], visibility: 'shown' }, 'stays', 'comesDown'],
    [{ kind: 'meet_profile', labels: ['contact', 'text'], visibility: 'hidden' }, 'shows', 'clearsBio'],
    [{ kind: 'meet_game_answer', labels: ['hold', 'scam'], visibility: 'hidden' }, 'shows', 'neverShown'],
    [{ kind: 'meet_status', visibility: 'gone' }, 'gone', 'gone'],
    // Words about a child hide the whole person until somebody decides, and either answer ends that.
    [{ ...child, kind: 'meet_profile', held, profileNow }, 'showsNow', 'showsWithout'],
    [{ ...child, kind: 'meet_prompt', held, profileNow }, 'showsNow', 'showsWithout'],
    // They deleted that profile and made a new one, which the same case hides.
    [{ ...child, kind: 'meet_profile', visibility: 'gone', held, profileNow }, 'showsNow', 'showsWithout'],
    [{ ...child, kind: 'meet_prompt', visibility: 'gone', held, profileNow }, 'showsNow', 'showsWithout'],
    // Dismissing the report about a child ended the hold; the filter found a number in this answer.
    [{ ...child, ...reportDismissed, kind: 'meet_prompt', profileNow }, 'shows', 'neverShown'],
    // They have no profile at all.
    [{ ...child, kind: 'meet_profile', visibility: 'gone' }, 'gone', 'gone'],
    [{ ...child, kind: 'meet_prompt' }, 'gone', 'gone'],
    [{ ...child, kind: 'meet_game_answer' }, 'shows', 'neverShown'],
  ];
  for (const [more, allowed, removed] of cases) {
    const label = JSON.stringify(more);
    assert.equal(effectOf(item(more), 'allow'), allowed, label);
    assert.equal(effectOf(item(more), 'remove'), removed, label);
  }
});

test('whoever decides words about a child is told that both answers show the person again', () => {
  const { effects, urgent } = words;
  for (const text of [effects.showsNow, effects.showsWithout]) {
    assert.match(text, /can( then)? see their profile again/);
    assert.match(text, /unless they are suspended or something else still hides it/);
  }
  const child = { priority: 1, labels: ['text', 'underage'], held: true, profileNow: {} };
  assert.equal(hidesTheirProfile(item({ ...child, kind: 'meet_profile' })), true);
  assert.equal(hidesTheirProfile(item({ ...child, kind: 'meet_prompt' })), true);
  // With no profile left there is nothing to hold, and the next one they make is hidden as well.
  const noProfile = { held: false, profileNow: undefined };
  assert.equal(hidesTheirProfile(item({ ...child, ...noProfile, kind: 'meet_profile' })), true);
  // They can be seen, so the page must not say that nobody else sees them.
  assert.equal(hidesTheirProfile(item({ ...child, ...reportDismissed, kind: 'meet_prompt' })), false);
  // A message or a game hides nobody, and neither do words about something else.
  assert.equal(hidesTheirProfile(item({ ...child, kind: 'meet_game_answer' })), false);
  assert.equal(
    hidesTheirProfile(item({ priority: 1, labels: ['hold', 'underage'], kind: 'meet_message' })),
    false,
  );
  assert.equal(
    hidesTheirProfile(item({ priority: 5, labels: ['contact', 'text'], kind: 'meet_profile' })),
    false,
  );
  assert.match(urgent.hidden, /Allow and Remove both end that/);
  assert.match(urgent.notHidden, /does not take them off Meet/);
});

test('the person is told what the server tells them, and no more', () => {
  const cases = [
    // A photo, and their own words: either way.
    [{ labels: ['photo'] }, 'approved', 'refused'],
    [{ kind: 'meet_prompt', labels: ['contact', 'text'] }, 'approved', 'refused'],
    // Reported: only that it was removed.
    [{ kind: 'meet_message', labels: ['harassment', 'report'], visibility: 'shown' }, 'nothing', 'refused'],
    // A chat: never, though it disappears in front of them.
    [{ kind: 'meet_message', labels: ['hold', 'sexual'], visibility: 'shown' }, 'nothing', 'goneQuietly'],
    [{ kind: 'meet_game_answer', labels: ['hold', 'sexual'] }, 'nothing', 'nothing'],
  ];
  for (const [more, allowed, removed] of cases) {
    const label = JSON.stringify(more);
    assert.equal(seenByThem(item(more), 'allow'), allowed, label);
    assert.equal(seenByThem(item(more), 'remove'), removed, label);
  }
});

test('refusing a photo needs a reason, and allowing one or removing words does not', () => {
  assert.equal(needsPhotoReason(item(), 'remove'), true);
  assert.equal(needsPhotoReason(item({ kind: 'meet_status' }), 'remove'), true);
  assert.equal(needsPhotoReason(item(), 'allow'), false);
  assert.equal(needsPhotoReason(item({ kind: 'meet_status', picturePaths: [] }), 'remove'), false);
  assert.equal(needsPhotoReason(item({ kind: 'meet_message', picturePaths: [] }), 'remove'), false);
  assert.equal(opensUrgentReport('underage_appearance'), true);
  assert.equal(opensUrgentReport('explicit'), false);
  assert.equal(opensUrgentReport(null), false);
});

test('the reasons are the ones the server takes, under 18 first, each with words', () => {
  const folder = new URL('../../../supabase/migrations/', import.meta.url);
  const lists = readdirSync(folder)
    .sort()
    .map((file) => readFileSync(new URL(file, folder), 'utf8'))
    .flatMap((sql) => sql.split(/(?=CREATE (?:OR REPLACE )?FUNCTION )/))
    .filter((part) => /^CREATE (?:OR REPLACE )?FUNCTION public\.admin_meet_decide_case\(/.test(part))
    .flatMap((part) => part.match(/p_reason_code NOT IN \(([^)]*)\)/)?.[1] ?? []);
  const accepted = lists.at(-1).match(/[a-z_]+/g);
  assert.deepEqual([...MEET_PHOTO_REASONS].sort(), accepted.sort());
  assert.equal(MEET_PHOTO_REASONS[0], 'underage_appearance');
  assert.deepEqual(Object.keys(words.photoReasons), [...MEET_PHOTO_REASONS]);
});
