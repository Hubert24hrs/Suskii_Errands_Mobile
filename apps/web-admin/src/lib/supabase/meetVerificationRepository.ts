// Meet photo verification (20261126120800_meet_v5_verification.sql): the selfies waiting for a
// person, the images they compare, and the decision.
//
// * The queue is admin_meet_verification_queue: oldest first, in the caller's country scope,
//   never their own attempt. It names the profile's photos as paths, never URLs.
// * The selfie is reached only through kyc-document-url (`subject: 'meet_verification'`), which
//   runs admin_meet_verification_access as the staff member first: the read is written to
//   audit.kyc_access before the path exists, and only then is it signed, for 300 s.
// * The profile photos are signed with the staff member's own token against `meet-media`, whose
//   read policy admits a verification officer only while that profile's attempt waits. They are
//   signed after the selfie, so nothing is shown unless the audited read succeeded first.
// * Nothing here keeps a URL. The screen holds them until they expire or the drawer closes.

import { AppError, ErrorCodes } from '@/mocks/errors';
import type {
  MeetVerificationDecision,
  MeetVerificationImages,
  MeetVerificationItem,
} from '@/mocks/types';

import { SupabaseAdminRepo } from './base';
import { SupabaseGateway } from './gateway';
import { isRejectReason, mapMeetVerificationRow } from './meetVerificationMappers';

/** What kyc-document-url signs the selfie for, and what the photos are signed for to match. */
const IMAGE_TTL_SECONDS = 300;

/** The reason written to audit.kyc_access with every selfie read. */
const ACCESS_REASON = 'meet_verification_review';

export class SupabaseMeetVerificationRepository extends SupabaseAdminRepo {
  async listQueue(): Promise<MeetVerificationItem[]> {
    const rows = await this.gw.rpcRows('admin_meet_verification_queue', { p_limit: 100 });
    return rows.map(mapMeetVerificationRow);
  }

  /** The item as the queue returned it: its photo paths are what gets signed. */
  async openImages(item: MeetVerificationItem): Promise<MeetVerificationImages> {
    await this.requireRecentMfa('meetVerification.view');
    const verificationId = item.id;

    const response = await this.gw.invoke('kyc-document-url', {
      subject: 'meet_verification',
      verification_id: verificationId,
      reason_code: ACCESS_REASON,
    });
    const selfieUrl = response['url'];
    if (typeof selfieUrl !== 'string' || selfieUrl === '') {
      throw new AppError(ErrorCodes.internal);
    }

    const signed = await this.gw.signedUrls(
      'meet-media',
      item.photos.map((p) => p.mediaPath),
      IMAGE_TTL_SECONDS,
    );
    const photosExpireAt = new Date(Date.now() + IMAGE_TTL_SECONDS * 1000);
    return {
      verificationId,
      selfie: {
        url: selfieUrl,
        expiresAt: SupabaseGateway.asTimestamp(response['expires_at']),
      },
      photos: item.photos.map((photo) => {
        const url = signed.get(photo.mediaPath);
        return { ...photo, image: url ? { url, expiresAt: photosExpireAt } : null };
      }),
    };
  }

  async decide(
    verificationId: string,
    approve: boolean,
    reasonCode: string | null,
    idempotencyKey: string,
  ): Promise<MeetVerificationDecision> {
    if (approve ? reasonCode !== null : !isRejectReason(reasonCode)) {
      throw new AppError('ERR_INVALID_ARGUMENT');
    }
    await this.requireRecentMfa('meetVerification.review');
    // p_reason_code has no default: an approval sends it as an explicit NULL.
    const result = (await this.gw.rpc(
      'admin_meet_decide_verification',
      {
        p_idempotency_key: idempotencyKey,
        p_verification_id: verificationId,
        p_approve: approve,
        p_reason_code: approve ? null : reasonCode,
      },
      { keepNull: true },
    )) as Record<string, unknown> | null;
    return {
      verificationId,
      status: result?.['status'] === 'rejected' ? 'rejected' : approve ? 'approved' : 'rejected',
    };
  }
}
