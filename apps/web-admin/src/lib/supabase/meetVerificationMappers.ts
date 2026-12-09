// Row → view mapping for the Meet selfie queue (admin_meet_verification_queue returns one jsonb
// object per waiting attempt). Pure and import-free at runtime, so `node --test` loads it.

import type {
  MeetVerificationItem,
  MeetVerificationPhoto,
  MeetVerificationRejectReason,
} from '@/mocks/types';

type Row = Record<string, unknown>;

/** The reason code the console sends must be one the function accepts; anything else is refused. */
export function isRejectReason(value: unknown): value is MeetVerificationRejectReason {
  return (
    value === 'pose_mismatch' ||
    value === 'not_same_person' ||
    value === 'not_clear' ||
    value === 'no_face' ||
    value === 'underage_appearance' ||
    value === 'other'
  );
}

function mapPhoto(row: Row): MeetVerificationPhoto | null {
  const mediaPath = row['media_path'];
  if (typeof mediaPath !== 'string' || mediaPath === '') return null;
  const status = row['status'] === 'pending_review' ? 'pending_review' : 'approved';
  const thumb = row['thumb_path'];
  return {
    photoId: String(row['photo_id']),
    position: Number(row['position'] ?? 0),
    status,
    mediaPath,
    thumbPath: typeof thumb === 'string' && thumb !== '' ? thumb : undefined,
  };
}

export function mapMeetVerificationRow(row: Row): MeetVerificationItem {
  const photos = Array.isArray(row['photos'])
    ? (row['photos'] as Row[])
        .map(mapPhoto)
        .filter((p): p is MeetVerificationPhoto => p !== null)
        .sort((a, b) => a.position - b.position)
    : [];
  return {
    id: String(row['verification_id']),
    profileId: String(row['profile_id']),
    firstName: String(row['first_name'] ?? ''),
    country: String(row['country_code'] ?? '').trim(),
    poseKey: String(row['pose_key'] ?? ''),
    submittedAt: new Date(String(row['submitted_at'])),
    alreadyVerified: row['already_verified'] === true,
    attempts30d: Number(row['attempts_30d'] ?? 0),
    photos,
  };
}
