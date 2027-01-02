// Unit tests for what an officer reads of a verification step. Run: npm test -w apps/web-admin
// The payloads are shaped as get_kyc_step_payload returns them
// (supabase/migrations/20261230210400_officer_sees_the_whole_id.sql).
import assert from 'node:assert/strict';
import { test } from 'node:test';

import {
  documentIsCurrent,
  mapDecidedStep,
  mapIdPayload,
  mapStepDetails,
  sentAgainSince,
  stepHasTypedDetails,
  withRememberedDecisions,
} from '../src/lib/supabase/verificationMappers.ts';

// Six digits after the point, as the server writes every time. A Date has three.
const APPROVED_AT = '2026-12-30T21:20:27.123456+00:00';
/** The whole answer for one person, as pgTAP 187 pins it. */
const payload = (over = {}) => ({
  id_type: 'nin',
  id_number: '18700000001',
  issuing_country: 'NG',
  issuing_country_given: false,
  number_on_another_account: false,
  first_name: 'Ada',
  last_name: 'Nwosu',
  date_of_birth: '1992-03-04',
  number: {
    step_id: 's1', status: 'verified', reason_key: null,
    submitted_at: '2026-12-30T20:00:00.000001+00:00', reviewed_at: APPROVED_AT,
  },
  photo: {
    step_id: 's2', status: 'in_review', reason_key: null,
    submitted_at: '2026-12-30T20:00:00.000001+00:00', reviewed_at: null, upload_refs: ['u1/front.jpg'],
  },
  ...over,
});

test('the whole ID of one person, with both halves as they stand', () => {
  const { idCase, details } = mapIdPayload(payload(), 'u1');
  assert.deepEqual(details, {
    idType: 'nin', idNumber: '18700000001', issuingCountry: 'NG', issuingCountryGiven: false,
    firstName: 'Ada', lastName: 'Nwosu', dateOfBirth: '1992-03-04',
  });
  assert.equal(idCase.personId, 'u1');
  assert.deepEqual([idCase.number.stepId, idCase.number.status], ['s1', 'verified']);
  assert.deepEqual([idCase.photo.status, idCase.photo.uploadRefs], ['in_review', ['u1/front.jpg']]);
  assert.equal(idCase.numberOnFile, true);
  assert.equal(idCase.numberOnAnotherAccount, false);
  // The very text that came. It names the approval that is taken back.
  assert.equal(idCase.number.reviewedAt, APPROVED_AT);
  assert.notEqual(new Date(APPROVED_AT).toISOString().replace('Z', '+00:00'), APPROVED_AT);
});

test('a number without a photo, without a name and without a country that was named', () => {
  const { idCase, details } = mapIdPayload(
    payload({ photo: null, first_name: null, last_name: null, date_of_birth: null }),
    'u1',
  );
  assert.equal(idCase.photo, null);
  assert.deepEqual([details.firstName, details.lastName, details.dateOfBirth], [undefined, undefined, undefined]);
  assert.equal(details.issuingCountryGiven, false);
});

test('a photo whose number was let go, or never came', () => {
  const gone = {
    id_type: null, id_number: null, issuing_country: null, issuing_country_given: null,
    number_on_another_account: false, first_name: null, last_name: null, date_of_birth: null,
  };
  const refused = mapIdPayload(
    payload({ ...gone, number: { step_id: 's1', status: 'rejected', reason_key: 'kycRejectMismatch', submitted_at: APPROVED_AT, reviewed_at: APPROVED_AT } }),
    'u1',
  );
  assert.equal(refused.details, null);
  assert.equal(refused.idCase.numberOnFile, false);
  assert.equal(refused.idCase.number.reasonKey, 'kycRejectMismatch');
  assert.equal(mapIdPayload(payload({ ...gone, number: null }), 'u1').idCase.number, null);
  // The number's own step answers nothing at all then.
  assert.equal(mapIdPayload(null, 'u1'), null);
});

test('only a clear true is a warning, and a file is named once', () => {
  assert.equal(mapIdPayload(payload({ number_on_another_account: true }), 'u1').idCase.numberOnAnotherAccount, true);
  assert.equal(mapIdPayload(payload({ number_on_another_account: 'yes' }), 'u1').idCase.numberOnAnotherAccount, false);
  const photo = { ...payload().photo, upload_refs: ['u1/a.jpg', 'u1/b.jpg', 'u1/a.jpg', '', null] };
  assert.deepEqual(mapIdPayload(payload({ photo }), 'u1').idCase.photo.uploadRefs, ['u1/a.jpg', 'u1/b.jpg']);
  assert.deepEqual(
    mapIdPayload(payload({ photo: { ...photo, upload_refs: [] } }), 'u1').idCase.photo.uploadRefs,
    [],
  );
});

test('a row of what was decided keeps its time as it came', () => {
  const row = {
    step_id: 's1', user_id: 'u1', person_name: 'Ada N.', kind: 'government_id', decision: 'approved',
    reason_key: null, reviewer_id: 'o1', reviewer_name: 'Officer One', reviewed_at: APPROVED_AT,
    submitted_at: '2026-12-30T20:00:00+00:00', attempt_count: 2, country_code: 'NG',
  };
  assert.deepEqual(mapDecidedStep(row), {
    stepId: 's1', personId: 'u1', personName: 'Ada N.', country: 'NG', stepKind: 'government_id',
    decision: 'approved', reasonKey: undefined, reviewerName: 'Officer One', reviewedAt: APPROVED_AT,
  });
  // No member of staff, no name on the account.
  const other = mapDecidedStep({ ...row, decision: 'rejected', reason_key: 'kycRejectOther', reviewer_name: null, person_name: null });
  assert.deepEqual([other.decision, other.reasonKey, other.reviewerName, other.personName], ['rejected', 'kycRejectOther', undefined, undefined]);
});

test('an unknown key is kept, after the known ones', () => {
  const fields = mapStepDetails({ zeta: 'z', line1: '4 Allen Avenue', alpha: 'a', city: 'Ikeja' });
  assert.deepEqual(fields.map((f) => f.key), ['line1', 'city', 'alpha', 'zeta']);
});

test('blank and non-text values are dropped', () => {
  const fields = mapStepDetails({ line1: '  4 Allen Avenue ', line2: '   ', nested: { a: 1 }, flag: true });
  assert.deepEqual(fields, [{ key: 'line1', value: '4 Allen Avenue' }]);
});

test('nothing on file is null, not an empty list', () => {
  assert.equal(mapStepDetails(null), null);
  assert.equal(mapStepDetails(undefined), null);
  assert.equal(mapStepDetails([]), null);
  assert.equal(mapStepDetails({}), null);
  assert.equal(mapStepDetails('12345678901'), null);
});

test('only the steps that are answered in words offer the read', () => {
  // An ID number is read on the page of the ID, beside its photo.
  assert.equal(stepHasTypedDetails('government_id'), false);
  assert.equal(stepHasTypedDetails('guarantor'), true);
  assert.equal(stepHasTypedDetails('id_document_capture'), false);
  assert.equal(stepHasTypedDetails('police_clearance'), false);
  assert.equal(stepHasTypedDetails(undefined), false);
});

const item = (id, subjectId, stepKind, uploadRefs) => ({
  id,
  kind: 'vehicle_document',
  stepKind,
  subjectType: 'provider',
  subjectId,
  subjectName: 'A provider',
  country: 'NG',
  submittedAt: new Date('2026-12-20T09:00:00Z'),
  status: 'in_review',
  priority: 'normal',
  uploadRefs,
});
const business = (id, over = {}) => ({
  ...item(id, id.slice(4), undefined, []),
  kind: 'business_document',
  subjectType: 'business',
  ...over,
});

test('a business that was sent again wins over the decision remembered for it', () => {
  const rejected = business('org:b1', { status: 'rejected' });
  const decided = new Map([['org:b1', rejected]]);
  const again = business('org:b1', { submittedAt: new Date('2026-12-21T10:00:00Z') });
  assert.deepEqual(withRememberedDecisions([again], decided), [again]);
  // Let go of, so it cannot come back once somebody else has decided the new one.
  assert.equal(decided.has('org:b1'), false);
  assert.deepEqual(withRememberedDecisions([], decided), []);
});

test('a business decided in this tab still shows once it has left the queue', () => {
  const approved = business('org:b1', { status: 'approved' });
  const decided = new Map([['org:b1', approved]]);
  const waiting = item('s9', 'u9', 'vehicle_documents', []);
  assert.deepEqual(withRememberedDecisions([waiting], decided), [waiting, approved]);
  // A queue read that started before the decision still holds the row; the decision is kept.
  const lateRead = business('org:b1');
  assert.deepEqual(withRememberedDecisions([lateRead], decided), [lateRead]);
  assert.equal(decided.get('org:b1'), approved);
});

test('a decision is refused on something the officer has not seen', () => {
  const seen = item('s1', 'u1', 'vehicle_documents', ['u1/insurance.jpg']);
  assert.equal(sentAgainSince(seen, { ...seen }), false);
  assert.equal(sentAgainSince(seen, { ...seen, submittedAt: new Date('2026-12-21T10:00:00Z') }), true);
  assert.equal(sentAgainSince(seen, { ...seen, uploadRefs: ['u1/new.jpg'] }), true);
  // A document that is no longer listed is nothing new to look at.
  assert.equal(sentAgainSince(seen, { ...seen, uploadRefs: [] }), false);
});

test('a link belongs to the document it opened, not to the one that replaced it', () => {
  const now = item('s1', 'u1', 'vehicle_documents', ['u1/new.jpg']);
  const opened = (over) => ({ itemId: 's1', file: new Blob(['x']), ...over });
  assert.equal(documentIsCurrent(opened({ uploadRef: 'u1/new.jpg' }), now), true);
  assert.equal(documentIsCurrent(opened({ uploadRef: 'u1/old.jpg' }), now), false);
  assert.equal(documentIsCurrent(opened({ itemId: 's7', uploadRef: 'u1/new.jpg' }), now), false);
});
