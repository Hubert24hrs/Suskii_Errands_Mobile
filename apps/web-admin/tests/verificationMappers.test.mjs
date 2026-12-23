// Unit tests for what an officer reads of a typed verification step. Run: npm test -w apps/web-admin
// The payloads are shaped as get_kyc_step_payload returns them
// (supabase/migrations/20261220160000_provider_verification_by_officer.sql).
import assert from 'node:assert/strict';
import { test } from 'node:test';

import {
  grantIsCurrent,
  mapStepDetails,
  sentAgainSince,
  stepHasTypedDetails,
  withRememberedDecisions,
  withSiblingDocuments,
} from '../src/lib/supabase/verificationMappers.ts';

test('an ID number payload reads type, number, country, in that order', () => {
  const fields = mapStepDetails({ issuing_country: 'NG', id_number: '12345678901', id_type: 'nin' });
  assert.deepEqual(fields, [
    { key: 'id_type', value: 'nin' },
    { key: 'id_number', value: '12345678901' },
    { key: 'issuing_country', value: 'NG' },
  ]);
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

test('only the typed steps offer the read', () => {
  assert.equal(stepHasTypedDetails('government_id'), true);
  assert.equal(stepHasTypedDetails('guarantor'), true);
  assert.equal(stepHasTypedDetails('id_document_capture'), false);
  assert.equal(stepHasTypedDetails('police_clearance'), false);
  assert.equal(stepHasTypedDetails(undefined), false);
});

const item = (id, subjectId, stepKind, uploadRefs) => ({
  id,
  kind: 'id_document',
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

test('an ID number carries the same person\'s ID photo', () => {
  const out = withSiblingDocuments([
    item('s1', 'u1', 'government_id', []),
    item('s2', 'u1', 'id_document_capture', ['u1/front.jpg']),
    item('s3', 'u2', 'government_id', []),
    item('s4', 'u3', 'id_document_capture', ['u3/front.jpg']),
  ]);
  assert.deepEqual(out[0].uploadRefs, ['u1/front.jpg']);
  assert.deepEqual(out[1].uploadRefs, ['u1/front.jpg']);
  // Nobody else's photograph: this person's photo step is not in the queue.
  assert.deepEqual(out[2].uploadRefs, []);
  assert.deepEqual(out[3].uploadRefs, ['u3/front.jpg']);
});

test('a step sent again wins over the decision remembered for it', () => {
  const rejected = { ...item('s2', 'u1', 'id_document_capture', ['u1/old.jpg']), status: 'rejected' };
  const decided = new Map([['s2', rejected]]);
  const again = {
    ...item('s2', 'u1', 'id_document_capture', ['u1/new.jpg']),
    submittedAt: new Date('2026-12-21T10:00:00Z'),
  };
  assert.deepEqual(withRememberedDecisions([again], decided), [again]);
  // Let go of, so it cannot come back once somebody else has decided the new one.
  assert.equal(decided.has('s2'), false);
  assert.deepEqual(withRememberedDecisions([], decided), []);
});

test('a decision made in this tab still shows once the step has left the queue', () => {
  const approved = { ...item('s2', 'u1', 'id_document_capture', ['u1/front.jpg']), status: 'approved' };
  const decided = new Map([['s2', approved]]);
  const waiting = item('s9', 'u9', 'government_id', []);
  assert.deepEqual(withRememberedDecisions([waiting], decided), [waiting, approved]);
  // A queue read that started before the decision still holds the row; the decision is kept.
  const lateRead = item('s2', 'u1', 'id_document_capture', ['u1/front.jpg']);
  assert.deepEqual(withRememberedDecisions([lateRead], decided), [lateRead]);
  assert.equal(decided.get('s2'), approved);
});

test('an ID number keeps the photo after the photo has been decided', () => {
  const approved = { ...item('s2', 'u1', 'id_document_capture', ['u1/front.jpg']), status: 'approved' };
  const number = item('s1', 'u1', 'government_id', []);
  const out = withSiblingDocuments(withRememberedDecisions([number], new Map([['s2', approved]])));
  assert.deepEqual(out[0].uploadRefs, ['u1/front.jpg']);
  // The server's own answer stands when it gives one.
  const fromServer = item('s1', 'u1', 'government_id', ['u1/newest.jpg']);
  const kept = withSiblingDocuments(withRememberedDecisions([fromServer], new Map([['s2', approved]])));
  assert.deepEqual(kept[0].uploadRefs, ['u1/newest.jpg']);
});

test('an ID number keeps the photo the server put on its row', () => {
  // kyc_review_queue sends the photo with the number, whatever was decided about the photo
  // (supabase/migrations/20261222120330_id_photo_and_standing.sql).
  const number = item('s1', 'u1', 'government_id', ['u1/front.jpg', 'u1/back.jpg']);
  // The photo was decided on another day or by somebody else, so its row is not here.
  assert.deepEqual(withSiblingDocuments(withRememberedDecisions([number], new Map())), [number]);
  // Both wait: each lists the files once.
  const photo = item('s2', 'u1', 'id_document_capture', ['u1/front.jpg', 'u1/back.jpg']);
  assert.deepEqual(withSiblingDocuments([number, photo]), [number, photo]);
});

test('a decision is refused on something the officer has not seen', () => {
  const seen = item('s1', 'u1', 'government_id', ['u1/front.jpg']);
  assert.equal(sentAgainSince(seen, { ...seen }), false);
  assert.equal(sentAgainSince(seen, { ...seen, submittedAt: new Date('2026-12-21T10:00:00Z') }), true);
  // Only the photo was sent again: the number's own time does not move.
  assert.equal(sentAgainSince(seen, { ...seen, uploadRefs: ['u1/new.jpg'] }), true);
  // A document that is no longer listed is nothing new to look at.
  assert.equal(sentAgainSince(seen, { ...seen, uploadRefs: [] }), false);
});

test('a link belongs to the document it opened, not to the one that replaced it', () => {
  const now = item('s1', 'u1', 'government_id', ['u1/new.jpg']);
  const grant = (over) => ({
    itemId: 's1', viewToken: 't', url: 'https://example.test/x', expiresAt: new Date(), ...over,
  });
  assert.equal(grantIsCurrent(grant({ uploadRef: 'u1/new.jpg' }), now), true);
  assert.equal(grantIsCurrent(grant({ uploadRef: 'u1/old.jpg' }), now), false);
  assert.equal(grantIsCurrent(grant({ itemId: 's7', uploadRef: 'u1/new.jpg' }), now), false);
});
