// What an officer may decide about somebody's ID, and what the person is asked for afterwards.
// Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

import './support/console.mjs';

const {
  afterDecision, askedFor, birthDateText, idCaseRows, idChangedSince, idHalfOf, idStepsOf, issuerName,
  numberBlock, numberGoesToo, photoHasNoFile,
} = await import('../src/lib/idCase.ts');
const { ID_REASONS, KYC_REJECTION_KEYS, canBeTakenBack, reasonOfKey } = await import('../src/lib/kycReasons.ts');
const { dict } = await import('../src/lib/i18n.ts');
// The website's own table of what somebody can still send. It is the app's as well.
const { idStateOf } = await import('../../web-customer/src/lib/idState.ts');

const STATUSES = ['not_started', 'consent_pending', 'in_progress', 'in_review', 'verified', 'rejected', 'expired'];
const SENT = new Date('2026-12-28T09:00:00Z');
const half = (stepId, status, more = {}) => ({ stepId, status, submittedAt: SENT, ...more });
const idCase = (number, photo, more = {}) => ({
  personId: 'u1',
  number: number && half('n1', number),
  photo: photo && { ...half('p1', photo), uploadRefs: ['u1/a.jpg'] },
  numberOnFile: ![null, 'not_started', 'consent_pending', 'rejected'].includes(number),
  numberOnAnotherAccount: false,
  ...more,
});

const step = (stepKind, personId, more = {}) => ({
  id: `${personId}-${stepKind}`, kind: 'id_document', stepKind, subjectType: 'provider', subjectId: personId,
  subjectName: `Person ${personId}`, country: 'NG', submittedAt: SENT, status: 'in_review',
  priority: 'normal', uploadRefs: [], ...more,
});
const number = (personId, more) => step('government_id', personId, more);
const photo = (personId, more) => step('id_document_capture', personId, { uploadRefs: [`${personId}/a.jpg`], ...more });
const decided = (personId, stepKind, decision) => ({
  stepId: `${personId}-${stepKind}`, personId, country: 'NG', stepKind, decision, reviewedAt: '2026-12-30T10:00:00.123456+00:00',
});
const at = (hour) => new Date(`2026-12-31T${hour}:00:00Z`);

test('one line for each person, whatever waits of their ID', () => {
  const rows = idCaseRows([
    number('u1', { uploadRefs: ['u1/a.jpg'], submittedAt: at('08') }),
    photo('u1', { submittedAt: at('09'), priority: 'high' }),
    photo('u2', { submittedAt: at('07') }),
    step('address', 'u3'),
  ]);
  assert.deepEqual(rows.map((row) => [row.personId, row.waiting]), [['u2', ['photo']], ['u1', ['number', 'photo']]]);
  // An officer can work on it since the last piece came in.
  assert.deepEqual(rows[1].submittedAt, at('09'));
  assert.equal(rows[1].priority, 'high');
  assert.equal(rows[1].personName, 'Person u1');
  assert.deepEqual(rows[1].steps, { number: 'u1-government_id', photo: 'u1-id_document_capture' });
});

test('a number without its photo waits for the person, and stands below the work', () => {
  const rows = idCaseRows(
    [number('old', { submittedAt: at('01') }), photo('new', { submittedAt: at('20') })],
  );
  assert.deepEqual(rows.map((row) => [row.personId, row.waiting, row.photoMissing]), [
    ['new', ['photo'], undefined],
    ['old', [], 'notSent'],
  ]);
});

test("the files on the number's row say that there was a photo, and not that it is good", () => {
  const waiting = [number('u1', { uploadRefs: ['u1/a.jpg'] })];
  const seenAs = (...list) => idCaseRows(waiting, list).map((row) => [row.waiting, row.photoMissing])[0];
  assert.deepEqual(seenAs(decided('u1', 'id_document_capture', 'rejected')), [[], 'refused']);
  assert.deepEqual(seenAs(decided('u1', 'id_document_capture', 'approved')), [['number'], undefined]);
  // Decided longer ago than the list goes back: the page of the ID will tell.
  assert.deepEqual(seenAs(decided('u2', 'id_document_capture', 'rejected')), [['number'], undefined]);
  // The photo was refused and has come again since: its own row says so.
  const again = [...waiting, photo('u1')];
  assert.deepEqual(idCaseRows(again, [decided('u1', 'id_document_capture', 'rejected')])[0].waiting, ['number', 'photo']);
});

test("the steps of an ID come from both lists, because the number's step can answer nothing", () => {
  assert.deepEqual(
    idStepsOf('u1', [number('u1'), number('u2')], [decided('u1', 'id_document_capture', 'rejected'), decided('u1', 'address', 'approved')]),
    { number: 'u1-government_id', photo: 'u1-id_document_capture' },
  );
  assert.deepEqual(idStepsOf('u9', [number('u1')], []), {});
  assert.deepEqual([idHalfOf('government_id'), idHalfOf('id_document_capture'), idHalfOf('address'), idHalfOf(undefined)], ['number', 'photo', undefined, undefined]);
});

test('a number can be approved only beside a photo that waits or is approved, with a file behind it', () => {
  const open = STATUSES.filter((p) => numberBlock(idCase('in_review', p)) === undefined);
  assert.deepEqual(open, ['in_review', 'verified']);
  assert.equal(numberBlock(idCase('in_review', null)), 'photoNotSent');
  assert.equal(numberBlock(idCase('in_review', 'rejected')), 'photoRefused');
  assert.equal(numberBlock(idCase('in_review', 'expired')), 'photoExpired');
  // The server takes a photo step without a file for a photo. An officer has nothing to look at.
  const empty = idCase('in_review', 'in_review', { photo: { ...half('p1', 'in_review'), uploadRefs: [] } });
  assert.equal(numberBlock(empty), 'noFile');
  assert.equal(photoHasNoFile(empty), true);
  assert.equal(photoHasNoFile(idCase('in_review', 'in_review')), false);
  assert.equal(photoHasNoFile(idCase('in_review', null)), false);
  // A step of before 2026-12-21 can have no number behind it.
  assert.equal(numberBlock(idCase('in_review', 'in_review', { numberOnFile: false })), 'notOnFile');
  for (const why of ['photoNotSent', 'photoRefused', 'photoExpired', 'noFile', 'notOnFile', 'notSeen', 'notAllSeen']) {
    assert.ok(dict.verification.id.block[why], why);
  }
  assert.match(dict.verification.id.block.photoNotSent, /No photo yet/);
});

test('something sent since is something nobody has looked at', () => {
  const seen = idCase('in_review', 'in_review');
  const queue = (...items) => items;
  const same = [number('u1', { uploadRefs: ['u1/a.jpg'] }), photo('u1')];
  assert.equal(idChangedSince(seen, same), false);
  // Decided meanwhile, here or elsewhere: nothing new has come.
  assert.equal(idChangedSince(seen, []), false);
  assert.equal(idChangedSince(seen, queue(photo('u1', { submittedAt: at('10') }))), true);
  // The number was put right while the photo waits with its old time.
  assert.equal(idChangedSince(seen, queue(number('u1', { submittedAt: at('10'), uploadRefs: ['u1/a.jpg'] }), photo('u1'))), true);
  // A photo that only the number's row names.
  assert.equal(idChangedSince(seen, queue(number('u1', { uploadRefs: ['u1/b.jpg'] }))), true);
  // A number that had no photo, and has one now.
  const alone = idCase('in_review', null);
  assert.equal(idChangedSince(alone, queue(number('u1'))), false);
  assert.equal(idChangedSince(alone, queue(number('u1', { uploadRefs: ['u1/a.jpg'] }), photo('u1'))), true);
  // Refused in this opening and sent again at once.
  assert.equal(idChangedSince(idCase('rejected', 'in_review'), queue(number('u1', { uploadRefs: ['u1/a.jpg'] }), photo('u1'))), true);
  // What is no part of an ID does not count.
  assert.equal(idChangedSince(seen, queue(step('address', 'u1', { submittedAt: at('10') }))), false);
});

test('the approval of a number goes with a photo that has run out, and for no other reason', () => {
  for (const reason of ID_REASONS) {
    for (const n of STATUSES) {
      const goes = numberGoesToo(idCase(n, 'in_review'), 'photo', reason);
      assert.equal(goes, n === 'verified' && reason === 'docExpired', `${n}, ${reason}`);
      assert.equal(numberGoesToo(idCase(n, 'in_review'), 'number', reason), false);
    }
  }
  assert.equal(numberGoesToo(idCase(null, 'in_review'), 'photo', 'docExpired'), false);
});

test('what the dialog says the person is asked for is what their own page then asks', () => {
  const sendings = { number: 'numberOnly', photo: 'photoOnly', numberAndPhoto: 'numberAndPhoto' };
  const personsStep = (kind, { status, reasonKey } = { status: 'not_started' }) => ({
    kind, status, required: true, attemptCount: 1, rejectionReasonKey: reasonKey,
    ...(kind === 'government_id' && !['not_started', 'consent_pending', 'rejected'].includes(status) ? { idType: 'passport' } : {}),
  });
  let cases = 0;
  for (const which of ['number', 'photo']) {
    for (const decidedFrom of ['in_review', 'verified']) {
      for (const other of [null, ...STATUSES]) {
        for (const reason of ID_REASONS) {
          const before = which === 'number' ? idCase(decidedFrom, other) : idCase(other, decidedFrom);
          let after = afterDecision(before, which, { refusedFor: reason });
          if (numberGoesToo(before, which, reason)) after = afterDecision(after, 'number', { refusedFor: reason });
          const state = idStateOf({
            number: personsStep('government_id', after.number ?? undefined),
            photo: personsStep('id_document_capture', after.photo ?? undefined),
          });
          const text = `${which} ${decidedFrom}, the other ${other}, ${reason}`;
          assert.equal(state.sending, sendings[askedFor(before, which, reason)], text);
          // Nobody is left with a new ID that they cannot send.
          assert.equal(state.newNumberNeedsStaff, false, text);
          cases += 1;
        }
      }
    }
  }
  assert.equal(cases, 2 * 2 * 8 * 4);
  // A photo step without a file is no photo to keep.
  const empty = idCase('in_review', 'in_review', { photo: { ...half('p1', 'in_review'), uploadRefs: [] } });
  assert.equal(askedFor(empty, 'number', 'mismatch'), 'numberAndPhoto');
  for (const words of Object.values(dict.verification.id.asked)) assert.ok(words.length > 0);
});

test('the page knows what came of a decision without opening the ID again', () => {
  const before = idCase('in_review', 'in_review', { numberOnAnotherAccount: true });
  const approved = afterDecision(before, 'number', 'approved');
  assert.deepEqual([approved.number.status, approved.number.reviewedAt, approved.numberOnFile], ['verified', undefined, true]);
  const refused = afterDecision(before, 'number', { refusedFor: 'mismatch' });
  assert.deepEqual([refused.number.status, refused.number.reasonKey], ['rejected', 'kycRejectMismatch']);
  // The number is let go, and what was said about it with it.
  assert.deepEqual([refused.numberOnFile, refused.numberOnAnotherAccount], [false, false]);
  const photoRefused = afterDecision(before, 'photo', { refusedFor: 'docUnreadable' });
  assert.deepEqual([photoRefused.photo.status, photoRefused.photo.uploadRefs, photoRefused.numberOnFile], ['rejected', ['u1/a.jpg'], true]);
  assert.equal(before.number.status, 'in_review', 'what was there is left alone');
});

test('the four reasons an approval is taken back for are the ones the server knows', () => {
  assert.deepEqual(ID_REASONS.map((name) => KYC_REJECTION_KEYS[name]), [
    'kycRejectDocUnreadable', 'kycRejectDocExpired', 'kycRejectMismatch', 'kycRejectOther',
  ]);
  for (const name of Object.keys(KYC_REJECTION_KEYS)) {
    assert.equal(reasonOfKey(KYC_REJECTION_KEYS[name]), name);
    assert.ok(dict.verification.rejectionReasons[name], name);
  }
  assert.equal(reasonOfKey('something_older'), undefined);
  assert.equal(reasonOfKey(undefined), undefined);
  // Nobody took a face check's or a payout account's approval, so nobody takes it back.
  for (const kind of ['provider_facial', 'customer_facial', 'payout_account']) assert.equal(canBeTakenBack(kind), false, kind);
  for (const kind of ['government_id', 'id_document_capture', 'police_clearance', 'address', 'guarantor', 'credentials', 'vehicle_documents']) {
    assert.equal(canBeTakenBack(kind), true, kind);
  }
});

test('a birth date is the same day everywhere, with its month as a word', () => {
  assert.equal(birthDateText('1992-03-04'), '4 March 1992');
  assert.equal(birthDateText('1950-12-31'), '31 December 1950');
  assert.equal(birthDateText('2000-01-01'), '1 January 2000');
  // Anything else is shown as it is, and not left out.
  assert.equal(birthDateText('04/03/1992'), '04/03/1992');
  assert.equal(birthDateText('1992-13-04'), '1992-13-04');
});

test('the country that issued a passport has its name, also one Suskii is not open in', () => {
  const own = dict.dashboard.countries;
  assert.equal(issuerName('NG', own), 'Nigeria');
  assert.equal(issuerName('FR', own), 'France');
  assert.equal(issuerName('TZ', own), 'Tanzania');
  assert.equal(issuerName('', own), '');
  assert.equal(issuerName('not a code', own), 'not a code');
});

test('RB-05 leads an officer through an ID by the words and the rules of the page', () => {
  const runbook = readFileSync(new URL('../../../docs/runbooks/RB-05-kyc-vendor-outage.md', import.meta.url), 'utf8')
    .replaceAll('\r\n', '\n');
  const from = runbook.indexOf('\n## Checking an ID by hand\n');
  assert.ok(from >= 0);
  const text = runbook.slice(from, runbook.indexOf('\n## ', from + 1)).replaceAll(/\s+/g, ' ');
  const { verification, errors, nav } = dict;
  for (const words of [
    nav.verification,
    nav.directory,
    verification.tabs.id_document,
    verification.tabs.decided,
    verification.openCta,
    verification.approveCta,
    verification.id.photoMissing.notSent,
    verification.id.photoMissing.refused,
    verification.id.notGiven,
    verification.statuses.in_review,
    verification.statuses.approved,
    verification.statuses.rejected,
    verification.takeBack.cta,
    verification.takeBack.follows,
  ]) {
    assert.ok(text.includes(`*${words}*`), words);
  }
  // A message is named by how it begins.
  const { otherAccount, countryNotNamed } = verification.id;
  for (const message of [otherAccount, countryNotNamed, errors.ERR_SENT_AGAIN, errors.ERR_DECIDED_AGAIN]) {
    assert.ok(text.includes(message.split('. ')[0]), message);
  }

  // What the person is asked for next, while both halves wait.
  const both = idCase('in_review', 'in_review');
  const says = {
    number: 'The number. The photo stays',
    photo: 'A new photo. The number stays',
    numberAndPhoto: 'The number and a new photo',
  };
  for (const reason of ID_REASONS) {
    const row = text.match(new RegExp(`\\| ${verification.rejectionReasons[reason]} \\| ([^|]+) \\| ([^|]+) \\|`));
    assert.ok(row, reason);
    assert.equal(row[1], says[askedFor(both, 'number', reason)], `the number, ${reason}`);
    assert.ok(row[2].startsWith(says[askedFor(both, 'photo', reason)]), `the photo, ${reason}`);
    const goesToo = numberGoesToo(idCase('verified', 'in_review'), 'photo', reason);
    assert.equal(row[2].includes('the same press takes that approval back first'), goesToo, reason);
  }
});
