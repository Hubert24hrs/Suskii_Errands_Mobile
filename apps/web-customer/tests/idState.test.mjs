// What is true about somebody's ID and what they can still send (src/lib/idState.ts). The app has the
// same function, and both are held against one list of cases: the one in the app's test.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { repositoryFile } from './support/app.mjs';
import './support/site.mjs';

const { idState, idStateOf, lastSentAt, needsHandOver, nextToSend } = await import('../src/lib/idState.ts');

const APP_TEST = repositoryFile('packages/suskii_domain/test/id_state_test.dart');

/** The lines of one of the tables in the app's test, each as its cells. */
function tableOf(name) {
  const found = APP_TEST.match(new RegExp(`const String ${name} = '''\\n([^']*)''';`));
  assert.ok(found, `the app's test has no table ${name} any more`);
  return found[1]
    .split('\n')
    .filter((line) => line.trim() !== '')
    .map((line) => line.split('|').map((cell) => cell.trim().replace(/ +/g, ' ')));
}

/** `notStarted` in the app is `not_started` on the wire. */
const wire = (name) => name.replace(/[A-Z]/g, (letter) => `_${letter.toLowerCase()}`);

const STATUSES = ['not_started', 'consent_pending', 'in_progress', 'in_review', 'verified', 'rejected', 'expired'];

const step = (kind, status, more = {}) => ({ kind, status, required: true, attemptCount: 1, ...more });
// A reason on every status, so that one shown for a half that was not refused would be seen.
const numberStep = (status, idType, reason = 'kycRejectMismatch') =>
  step('government_id', status, { idType, rejectionReasonKey: reason });
const photoStep = (status, reason = 'kycRejectDocUnreadable') =>
  step('id_document_capture', status, { rejectionReasonKey: reason });

/** One state in the words of the app's tables. */
const told = (state) =>
  [
    state.stage,
    { nothing: '-', numberAndPhoto: 'all', numberOnly: 'number', photoOnly: 'photo' }[state.sending],
    state.kindRule,
    ...(state.anotherIdAllowed ? ['another'] : []),
    ...(state.newNumberNeedsStaff ? ['staff'] : []),
  ].join(' ');

test('every pair of the two statuses, as the app has it', () => {
  const pairs = tableOf('_table').map(([number, photo, withKind, withoutKind]) => {
    const [n, p] = [wire(number), wire(photo)];
    for (const [idType, expected] of [
      ['bvn', withKind],
      [undefined, withoutKind === '' ? withKind : withoutKind],
    ]) {
      const state = idStateOf({ number: numberStep(n, idType), photo: photoStep(p) });
      const which = `${n}, ${p}, kind on file: ${idType}`;
      assert.equal(told(state), expected, which);
      // The kind is named whenever the person does not have to choose it.
      assert.equal(state.idType, state.kindRule === 'ask' ? undefined : idType, which);
      // A reason belongs to a half that was refused, and to no other.
      assert.equal(state.numberReasonKey, n === 'rejected' ? 'kycRejectMismatch' : undefined, which);
      assert.equal(state.photoReasonKey, p === 'rejected' ? 'kycRejectDocUnreadable' : undefined, which);
    }
    return `${n} ${p}`;
  });
  assert.deepEqual(pairs.sort(), STATUSES.flatMap((n) => STATUSES.map((p) => `${n} ${p}`)).sort());
});

test("an officer's reason decides what is sent next, as in the app", () => {
  const cases = tableOf('_reasons');
  assert.ok(cases.length >= 17);
  for (const [half, why, number, photo, expected] of cases) {
    const n = wire(number);
    // The server forgets the kind together with a number it refuses.
    const idType = ['not_started', 'rejected'].includes(n) ? undefined : 'passport';
    const state = idStateOf({
      number: numberStep(n, idType, half === 'number' ? why : undefined),
      photo: photoStep(wire(photo), half === 'photo' ? why : undefined),
    });
    assert.equal(told(state), expected, `${half}, ${why}, ${number}, ${photo}`);
    assert.equal(state.idType, state.kindRule === 'ask' ? undefined : 'passport');
  }
});

test('the reason of an earlier refusal decides nothing', () => {
  const state = idStateOf({
    number: numberStep('in_review', 'nin', 'kycRejectDocExpired'),
    photo: photoStep('verified', 'kycRejectDocExpired'),
  });
  assert.equal(told(state), 'waiting - fixed');
});

test('what is sent next is always something the server takes', () => {
  for (const number of STATUSES) {
    for (const photo of STATUSES) {
      for (const idType of ['nin', undefined]) {
        for (const why of ['kycRejectMismatch', 'kycRejectDocUnreadable', 'kycRejectDocExpired']) {
          const { sending } = idStateOf({ number: numberStep(number, idType, why), photo: photoStep(photo, why) });
          const which = `${number}, ${photo}, ${idType}, ${why}`;
          const photoStays = photo === 'in_review' || photo === 'verified';
          // `submit_identity` without a photo wants a good one on file, and nobody is told to wait while
          // a half is not there.
          if (sending === 'numberOnly' || sending === 'nothing') assert.ok(photoStays, which);
          // An approved number refuses every other one.
          if (sending === 'numberOnly' || sending === 'numberAndPhoto') assert.notEqual(number, 'verified', which);
          // A photo alone needs the number it belongs to.
          if (sending === 'photoOnly') assert.ok(!['rejected', 'not_started'].includes(number), which);
        }
      }
    }
  }
});

test('a step that is not listed was not started', () => {
  const nothing = { number: undefined, photo: undefined };
  assert.equal(told(idStateOf(nothing)), 'notStarted all ask');
  assert.equal(idStateOf({ ...nothing, photo: photoStep('in_review') }).stage, 'numberMissing');
  assert.equal(idStateOf({ ...nothing, number: numberStep('in_progress', 'nin') }).stage, 'photoMissing');
});

test('a kind of ID that goes without a photo: the number decides alone', () => {
  const state = (number, { idType = 'nin', photo = 'not_started' } = {}) =>
    idStateOf({ number: numberStep(number, idType), photo: photoStep(photo), photoNeeded: false });
  assert.equal(told(state('in_progress')), 'waiting - fixed');
  assert.equal(told(state('in_review')), 'waiting - fixed');
  assert.equal(told(state('verified')), 'verified - fixed');
  assert.equal(told(state('expired')), 'expired all known');
  // An old photo that was refused is no reason to send one.
  const refused = state('in_review', { photo: 'rejected' });
  assert.equal(told(refused), 'waiting - fixed');
  assert.equal(refused.photoReasonKey, undefined);
  // Without a number on file nobody knows the kind.
  assert.equal(told(idStateOf({ number: numberStep('rejected'), photo: photoStep('not_started'), photoNeeded: false })), 'numberRefused all ask');
  assert.equal(told(idStateOf({ number: numberStep('not_started'), photo: photoStep('not_started'), photoNeeded: false })), 'notStarted all ask');
});

const profileOf = (steps, more = {}) => ({
  userId: 'user-1',
  kind: 'individual',
  serviceCategoryIds: [],
  serviceAreaIds: [],
  overallStatus: 'in_progress',
  steps,
  ...more,
});

test('the two halves are one thing where the country asks for both', () => {
  const both = profileOf([
    step('police_clearance', 'verified'),
    numberStep('in_progress', 'voters_card'),
    photoStep('not_started'),
  ]);
  assert.equal(idState(both)?.stage, 'photoMissing');
  assert.equal(idState(both)?.idType, 'voters_card');

  assert.equal(idState(profileOf([numberStep('in_review')])), undefined);
  // Filed before the country stopped asking for it.
  const optional = { ...photoStep('verified'), required: false };
  assert.equal(idState(profileOf([numberStep('in_review', 'nin'), optional])), undefined);
  assert.equal(idState(profileOf([])), undefined);
});

test('the pack says whether the kind on file has a photo', () => {
  const pack = { idTypeDetails: { nin: { needsPhoto: false } } };
  const sent = (idType) => profileOf([numberStep('in_progress', idType), photoStep('not_started')]);
  assert.equal(idState(sent('nin'), pack)?.stage, 'waiting');
  assert.equal(idState(sent('passport'), pack)?.stage, 'photoMissing');
});

// 2026-12-28: somebody sent the number of their ID alone and waited, and nothing they saw said that the
// photo was missing. The step itself is `in_review`; the person's own list calls it `in_progress`.
test('a number without its photo: the photo is missing, and only the photo is sent', () => {
  for (const status of ['in_review', 'in_progress']) {
    const profile = profileOf([numberStep(status, 'nin'), photoStep('not_started')]);
    assert.equal(told(idState(profile)), 'photoMissing photo fixed another', status);
    assert.equal(nextToSend(profile), 'government_id', status);
    assert.equal(needsHandOver(profile), false, status);
  }
});

const NOON = Date.UTC(2026, 11, 31, 12);
const at = (minutes) => new Date(NOON + minutes * 60_000);
/** Both halves with staff, the photo a minute after the number. */
const bothSent = () => [
  { ...numberStep('in_review', 'nin'), submittedAt: at(0) },
  { ...photoStep('in_review'), submittedAt: at(1) },
];

test('the ID counts once, and then the other steps come in the order of the list', () => {
  const next = (...steps) => nextToSend(profileOf(steps));
  assert.equal(next(numberStep('not_started'), photoStep('not_started')), 'government_id');
  assert.equal(next(numberStep('verified', 'nin'), photoStep('rejected')), 'government_id');
  assert.equal(next(...bothSent()), undefined);

  const others = [
    ...bothSent(),
    { ...step('credentials', 'not_started'), required: false },
    step('police_clearance', 'not_started'),
    step('address', 'rejected'),
  ];
  assert.equal(next(...others), 'police_clearance');
  others[3] = step('police_clearance', 'in_review');
  assert.equal(next(...others), 'address');
});

test('a country that asks for one half counts the steps themselves', () => {
  assert.equal(nextToSend(profileOf([numberStep('in_progress', 'nin')])), undefined);
  assert.equal(nextToSend(profileOf([photoStep('expired')])), 'id_document_capture');
});

test('everything is there and the server has not been told', () => {
  assert.equal(needsHandOver(profileOf(bothSent())), true);
  assert.deepEqual(lastSentAt(profileOf(bothSent())), at(1));
  // It was told of an earlier form, and one was sent again since.
  assert.equal(needsHandOver(profileOf(bothSent(), { submittedForReviewAt: at(0) })), true);
  // In the same moment: it has everything.
  assert.equal(needsHandOver(profileOf(bothSent(), { submittedForReviewAt: at(1) })), false);
  assert.equal(needsHandOver(profileOf(bothSent(), { submittedForReviewAt: at(2) })), false);
});

test('nothing to hand over while something is missing, before anything was sent, or for somebody verified', () => {
  assert.equal(needsHandOver(profileOf([bothSent()[0], photoStep('not_started')])), false);
  // A profile without times says nothing was sent.
  assert.equal(needsHandOver(profileOf([numberStep('in_review', 'nin'), photoStep('in_review')])), false);
  assert.equal(needsHandOver(profileOf([])), false);
  assert.equal(needsHandOver(profileOf(bothSent(), { overallStatus: 'verified' })), false);
  // What the country does not ask for does not count as sent.
  const optional = { ...step('credentials', 'in_review'), required: false, submittedAt: at(60) };
  assert.deepEqual(lastSentAt(profileOf([...bothSent(), optional])), at(1));
  assert.equal(needsHandOver(profileOf([optional])), false);
});
