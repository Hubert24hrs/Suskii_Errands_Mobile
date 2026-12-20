// Unit tests for what an officer reads of a typed verification step. Run: npm test -w apps/web-admin
// The payloads are shaped as get_kyc_step_payload returns them
// (supabase/migrations/20261220160000_provider_verification_by_officer.sql).
import assert from 'node:assert/strict';
import { test } from 'node:test';

import {
  mapStepDetails,
  stepHasTypedDetails,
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
