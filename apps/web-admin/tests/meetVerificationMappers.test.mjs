// Unit tests for the Meet selfie queue mapper. Run: npm test -w apps/web-admin
// The row is shaped exactly as admin_meet_verification_queue builds it
// (supabase/migrations/20261126120800_meet_v5_verification.sql).
import assert from 'node:assert/strict';
import { test } from 'node:test';

import {
  isRejectReason,
  mapMeetVerificationRow,
} from '../src/lib/supabase/meetVerificationMappers.ts';

const row = {
  verification_id: '0b6f2c7e-1111-4a8e-9a55-2d6f0e0c0001',
  profile_id: '7d1c9a40-2222-4c1d-8b3e-5f0a9e0c0002',
  first_name: 'Amaka',
  country_code: 'NG',
  pose_key: 'thumb_up',
  submitted_at: '2026-12-08T09:15:00+00:00',
  already_verified: false,
  attempts_30d: 2,
  photos: [
    { photo_id: 'p2', position: 1, status: 'pending_review', media_path: 'prof/p/p2.jpg', thumb_path: 'prof/pt/p2.jpg' },
    { photo_id: 'p1', position: 0, status: 'approved', media_path: 'prof/p/p1.jpg', thumb_path: null },
  ],
};

test('maps a queue row and orders the photos by position', () => {
  const item = mapMeetVerificationRow(row);
  assert.equal(item.id, row.verification_id);
  assert.equal(item.profileId, row.profile_id);
  assert.equal(item.firstName, 'Amaka');
  assert.equal(item.country, 'NG');
  assert.equal(item.poseKey, 'thumb_up');
  assert.equal(item.submittedAt.toISOString(), '2026-12-08T09:15:00.000Z');
  assert.equal(item.alreadyVerified, false);
  assert.equal(item.attempts30d, 2);
  assert.deepEqual(item.photos.map((p) => p.photoId), ['p1', 'p2']);
  assert.equal(item.photos[0].thumbPath, undefined);
  assert.equal(item.photos[1].status, 'pending_review');
  assert.equal(item.photos[1].mediaPath, 'prof/p/p2.jpg');
});

test('a profile with no photos still maps, and a photo without a path is dropped', () => {
  assert.deepEqual(mapMeetVerificationRow({ ...row, photos: [] }).photos, []);
  const item = mapMeetVerificationRow({ ...row, photos: [{ photo_id: 'x', position: 0, status: 'approved' }] });
  assert.deepEqual(item.photos, []);
});

test('only the reasons admin_meet_decide_verification accepts pass', () => {
  for (const code of ['pose_mismatch', 'not_same_person', 'not_clear', 'no_face', 'underage_appearance', 'other']) {
    assert.equal(isRejectReason(code), true, code);
  }
  for (const code of [null, undefined, '', 'mismatch', 'underage', 'kycRejectOther']) {
    assert.equal(isRejectReason(code), false, String(code));
  }
});
