// Meet photo verification: the selfie queue, the images a person compares, and the decision.
// Mirrors admin_meet_verification_queue, admin_meet_verification_access (behind
// kyc-document-url) and admin_meet_decide_verification: reading the images and deciding are
// both sensitive (a TOTP code in the last five minutes), and the signed images last 300 s.

import { AppError } from '../errors';
import {
  MEET_VERIFICATION_REJECT_REASONS,
  type MeetSignedImage,
  type MeetVerificationDecision,
  type MeetVerificationImages,
  type MeetVerificationItem,
} from '../types';
import { MockRepo } from './base';

export const MEET_IMAGE_TTL_MS = 300_000;

/** A plain placeholder picture, so the demo has something to compare. */
function placeholder(label: string, hue: number): string {
  const svg =
    `<svg xmlns="http://www.w3.org/2000/svg" width="300" height="375" viewBox="0 0 300 375">` +
    `<rect width="300" height="375" fill="hsl(${hue},45%,70%)"/>` +
    `<circle cx="150" cy="150" r="70" fill="hsl(${hue},35%,45%)"/>` +
    `<rect x="70" y="240" width="160" height="110" rx="50" fill="hsl(${hue},35%,45%)"/>` +
    `<text x="150" y="40" font-family="sans-serif" font-size="20" text-anchor="middle" fill="#222">${label}</text>` +
    `</svg>`;
  return `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svg)}`;
}

export class MockMeetVerificationRepository extends MockRepo {
  async listQueue(): Promise<MeetVerificationItem[]> {
    await this.gate();
    this.requirePermission('meetVerification.read');
    this.audit('meet.verification_queue.read', 'meet_verifications');
    return Object.values(this.db.meetVerifications)
      .filter((v) => v.status === 'submitted')
      .sort((a, b) => a.submittedAt.getTime() - b.submittedAt.getTime())
      .map(({ status: _status, reasonCode: _reason, ...item }) => item);
  }

  async openImages(queued: MeetVerificationItem): Promise<MeetVerificationImages> {
    await this.gate();
    this.requireSensitive('meetVerification.view');
    const verificationId = queued.id;
    const item = this.db.meetVerifications[verificationId];
    if (!item || item.status !== 'submitted') throw new AppError('ERR_MEET_VERIFICATION_NOT_FOUND');
    this.audit('meet.verification.access', `meet-verify/${verificationId}`);
    const expiresAt = new Date(this.now().getTime() + MEET_IMAGE_TTL_MS);
    const signed = (url: string): MeetSignedImage => ({ url, expiresAt });
    return {
      verificationId,
      selfie: signed(placeholder(`Selfie: ${item.poseKey}`, 200)),
      photos: item.photos.map((photo) => ({
        ...photo,
        image: signed(placeholder(`Photo ${photo.position + 1}`, 30 + photo.position * 40)),
      })),
    };
  }

  async decide(
    verificationId: string,
    approve: boolean,
    reasonCode: string | null,
    idempotencyKey: string,
  ): Promise<MeetVerificationDecision> {
    await this.gate();
    this.requireSensitive('meetVerification.review');
    if (
      (approve && reasonCode !== null) ||
      (!approve &&
        !(MEET_VERIFICATION_REJECT_REASONS as readonly string[]).includes(reasonCode ?? ''))
    ) {
      throw new AppError('ERR_INVALID_ARGUMENT');
    }
    return this.idempotent(
      'admin_meet_decide_verification',
      idempotencyKey,
      `${verificationId}:${approve}:${reasonCode ?? ''}`,
      () => {
        const item = this.db.meetVerifications[verificationId];
        if (!item) throw new AppError('ERR_MEET_VERIFICATION_NOT_FOUND');
        if (item.status !== 'submitted') throw new AppError('ERR_ILLEGAL_TRANSITION');
        item.status = approve ? 'approved' : 'rejected';
        item.reasonCode = reasonCode ?? undefined;
        this.audit('meet.verification.decide', `meet_verifications/${verificationId}`, reasonCode ?? undefined);
        return { verificationId, status: item.status };
      },
    );
  }
}
