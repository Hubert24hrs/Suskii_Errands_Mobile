// What an officer may decide about somebody's ID, and what the person is asked for afterwards.
// Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

import './support/console.mjs';

const {
  afterDecision, askedFor, birthDateText, idCaseRows, idChangedSince, idDecidedSince, idHalfOf, idStepsOf,
  issuerName, numberBlock, otherGoesToo, photoHasNoFile, refusalsOf, suspendedNow, takesNumberBack,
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

test('somebody else decided about the other half while this one was looked at', () => {
  const seen = idCase('in_review', 'in_review');
  const rows = { number: number('u1', { id: 'n1' }), photo: photo('u1', { id: 'p1' }) };
  assert.equal(idDecidedSince(seen, 'photo', [rows.number, rows.photo], false), false);
  assert.equal(idDecidedSince(seen, 'photo', [rows.photo], false), true);
  assert.equal(idDecidedSince(seen, 'number', [rows.number], false), true);
  // The half this press is about: it may have been this very press, whose answer was lost.
  assert.equal(idDecidedSince(seen, 'number', [rows.photo], false), false);
  assert.equal(idDecidedSince(seen, 'photo', [rows.number], false), false);
  // A full queue cannot tell whether it was decided or sent again, and says nothing about either.
  assert.equal(idDecidedSince(seen, 'number', [rows.photo], true), true);
  assert.equal(idDecidedSince(seen, 'number', [rows.number, rows.photo], true), false);
  // What did not wait on the screen cannot be gone.
  for (const other of [null, 'verified', 'rejected']) {
    assert.equal(idDecidedSince(idCase(other, 'in_review'), 'photo', [rows.photo], false), false, String(other));
  }
});

test('whoever is asked for the whole ID has both halves refused, and the number is the first of them', () => {
  const told = (...args) => refusalsOf(...args).map((one) => `${one.how} ${one.half}`);
  for (const which of ['number', 'photo']) {
    for (const reason of ID_REASONS) {
      const both = { number: ['docUnreadable', 'docExpired'], photo: ['docExpired'] }[which].includes(reason);
      for (const [n, nHow] of [['in_review', 'reject number'], ['verified', 'takeBack number']]) {
        for (const [p, pHow] of [['in_review', 'reject photo'], ['verified', 'takeBack photo']]) {
          const text = `the ${which}, ${reason}, ${n} and ${p}`;
          const own = which === 'number' ? nHow : pHow;
          assert.deepEqual(told(idCase(n, p), which, reason), both ? [nHow, pHow] : [own], text);
          const other = (which === 'number' ? pHow : nHow).split(' ')[0];
          assert.equal(otherGoesToo(idCase(n, p), which, reason), both ? other : undefined, text);
          assert.equal(takesNumberBack(idCase(n, p), which, reason), n === 'verified' && (both || which === 'number'), text);
        }
      }
    }
  }
  // A half that does not stand is not refused again, and a press that comes too late has nothing to do.
  assert.deepEqual(told(idCase('rejected', 'in_review'), 'photo', 'docExpired'), ['reject photo']);
  assert.deepEqual(told(idCase('verified', 'rejected'), 'number', 'docExpired'), ['takeBack number']);
  assert.deepEqual(told(idCase(null, 'verified'), 'photo', 'docExpired'), ['takeBack photo']);
  assert.deepEqual(told(idCase('rejected', 'rejected'), 'number', 'docExpired'), []);
  assert.deepEqual(told(idCase('rejected', 'verified'), 'number', 'mismatch'), []);
});

/** The halves the app up to 1.6.1 asks for. It goes by the status of each step and by nothing else, and
 * what waits or is approved cannot be tapped (`_nextToSend` and `_StepTile` in provider_kyc_page.dart
 * of that version). The website before version 1.7 did the same. */
const olderAppAsksFor = (of) =>
  ['number', 'photo'].filter((name) =>
    ['not_started', 'consent_pending', 'rejected', 'expired'].includes(of[name]?.status ?? 'not_started'));

test('what the dialog says the person is asked for is what their own page then asks, in every version', () => {
  const sendings = { number: 'numberOnly', photo: 'photoOnly', numberAndPhoto: 'numberAndPhoto' };
  const halves = { number: ['number'], photo: ['photo'], numberAndPhoto: ['number', 'photo'] };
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
          const after = refusalsOf(before, which, reason)
            .reduce((now, one) => afterDecision(now, one.half, { refusedFor: reason }), before);
          const state = idStateOf({
            number: personsStep('government_id', after.number ?? undefined),
            photo: personsStep('id_document_capture', after.photo ?? undefined),
          });
          const text = `${which} ${decidedFrom}, the other ${other}, ${reason}`;
          assert.equal(state.sending, sendings[askedFor(before, which, reason)], text);
          // Nobody is left with a new ID that they cannot send.
          assert.equal(state.newNumberNeedsStaff, false, text);
          // No half of an ID is ever "in progress" in the table: the server says so of a number without
          // its photo, and only to the person.
          if (other !== 'in_progress') {
            assert.deepEqual(olderAppAsksFor(after), halves[askedFor(before, which, reason)], text);
          }
          cases += 1;
        }
      }
    }
  }
  assert.equal(cases, 2 * 2 * 8 * 4);
  // A photo step without a file is no photo to keep, and a number step without a number is none either.
  // The status of both says nothing of it, so they are refused for whatever reason the other one is.
  for (const reason of ID_REASONS) {
    for (const status of ['in_review', 'verified']) {
      const noFile = idCase('in_review', status, { photo: { ...half('p1', status), uploadRefs: [] } });
      const noNumber = idCase(status, 'in_review', { numberOnFile: false });
      for (const [of, which] of [[noFile, 'number'], [noNumber, 'photo']]) {
        assert.equal(askedFor(of, which, reason), 'numberAndPhoto', `${which}, ${reason}`);
        const after = refusalsOf(of, which, reason)
          .reduce((now, one) => afterDecision(now, one.half, { refusedFor: reason }), of);
        assert.deepEqual(olderAppAsksFor(after), ['number', 'photo'], `${which}, ${reason}, ${status}`);
      }
    }
  }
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

test('somebody is suspended until the time that is given, and not longer', () => {
  const until = new Date('2027-01-31T12:00:00Z');
  assert.equal(suspendedNow({ suspendedUntil: until }, until.getTime() - 1), until);
  assert.equal(suspendedNow({ suspendedUntil: until }, until.getTime()), undefined);
  assert.equal(suspendedNow({}), undefined);
  const { suspended, id } = dict.verification;
  for (const words of [suspended.listed, suspended.kept, suspended.superAdmin]) assert.match(words, /suspended until \{date\}\./);
  // What a super admin has to know before they do it.
  assert.match(suspended.superAdmin, /any account can use it\. Do this only if the number belongs to somebody else\./);
  for (const how of ['reject', 'takeBack']) {
    assert.ok(id.together.number[how].includes('together with the photo'));
    assert.ok(id.together.photo[how].includes('together with the number'));
  }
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
  for (const message of [otherAccount, countryNotNamed, errors.ERR_SENT_AGAIN, errors.ERR_DECIDED_AGAIN, errors.ERR_ILLEGAL_TRANSITION]) {
    assert.ok(text.includes(message.split('. ')[0]), message);
  }
  assert.ok(text.includes(`*${verification.suspended.kept.split(' {date}')[0]}*`));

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
    for (const [cell, which, other] of [[row[1], 'number', 'photo'], [row[2], 'photo', 'number']]) {
      const goesToo = otherGoesToo(both, which, reason) ? `. The ${other} goes with it in the same press` : '';
      assert.equal(cell, `${says[askedFor(both, which, reason)]}${goesToo}`, `the ${which}, ${reason}`);
    }
  }
  // Support sends somebody whose ID has run out the same way, and the page does the rest in one press.
  const expired = text.slice(text.indexOf('### Their ID has run out'));
  const takesBack = expired.match(/takes back the approval of the \*\*(\w+)\*\*, with the reason \*([^*]+)\*/);
  const reason = ID_REASONS.find((name) => verification.rejectionReasons[name] === takesBack[2]);
  const asked = refusalsOf(idCase('verified', 'verified'), takesBack[1], reason)
    .reduce((now, one) => afterDecision(now, one.half, { refusedFor: reason }), idCase('verified', 'verified'));
  assert.deepEqual(olderAppAsksFor(asked), ['number', 'photo']);
});
