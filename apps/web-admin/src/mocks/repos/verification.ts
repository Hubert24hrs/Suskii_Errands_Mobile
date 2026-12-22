// Verification queues: claim / approve / reject, plus short-lived document
// viewing grants (60s tokens, role-gated, reauth-gated, audit-logged).

import { DOCUMENT_VIEW_TTL_MS } from '../behavior';
import { AppError, ErrorCodes } from '../errors';
import type {
  BusinessProfile,
  DocumentViewGrant,
  StepDetailField,
  VerificationKind,
  VerificationQueueItem,
  VerificationQueueStatus,
} from '../types';
import { sentAgainSince } from '../../lib/supabase/verificationMappers';
import { MockRepo } from './base';

export interface VerificationFilter {
  kind?: VerificationKind;
  status?: VerificationQueueStatus;
  country?: string;
}

export class MockVerificationRepository extends MockRepo {
  async listQueue(filter?: VerificationFilter): Promise<VerificationQueueItem[]> {
    await this.gate();
    const admin = this.requirePermission('verification.read');
    return Object.values(this.db.verificationQueue).filter((item) => {
      if (!this.inScope(admin, item.country)) return false;
      if (filter?.kind && item.kind !== filter.kind) return false;
      if (filter?.status && item.status !== filter.status) return false;
      if (filter?.country && item.country !== filter.country) return false;
      return true;
    });
  }

  async getItem(itemId: string): Promise<VerificationQueueItem> {
    await this.gate();
    this.requirePermission('verification.read');
    const item = this.db.verificationQueue[itemId];
    if (!item) throw new AppError(ErrorCodes.unknown);
    return item;
  }

  async claim(itemId: string, idempotencyKey: string): Promise<VerificationQueueItem> {
    await this.gate();
    const admin = this.requirePermission('verification.claim');
    return this.idempotent(`verification.claim:${itemId}`, idempotencyKey, '', () => {
      const item = this.db.verificationQueue[itemId];
      if (!item) throw new AppError(ErrorCodes.unknown);
      if (item.status === 'approved' || item.status === 'rejected') {
        throw new AppError(ErrorCodes.alreadyReviewed);
      }
      if (item.status === 'in_review') throw new AppError(ErrorCodes.invalidState);
      item.status = 'in_review';
      item.claimedByAdminId = admin.id;
      this.audit('verification.claim', `verification/${itemId}`);
      return item;
    });
  }

  async approve(
    itemId: string,
    idempotencyKey: string,
    seen?: VerificationQueueItem,
  ): Promise<VerificationQueueItem> {
    await this.gate();
    this.requirePermission('verification.review');
    return this.idempotent(`verification.approve:${itemId}`, idempotencyKey, '', () => {
      const item = this.requireReviewable(itemId, seen);
      item.status = 'approved';
      item.reviewedAt = this.now();
      this.setSubjectVerification(item, 'verified');
      this.audit('verification.approve', `verification/${itemId}`);
      return item;
    });
  }

  async reject(
    itemId: string,
    reasonKey: string,
    idempotencyKey: string,
    seen?: VerificationQueueItem,
  ): Promise<VerificationQueueItem> {
    await this.gate();
    this.requirePermission('verification.review');
    return this.idempotent(
      `verification.reject:${itemId}`,
      idempotencyKey,
      reasonKey,
      () => {
        const item = this.requireReviewable(itemId, seen);
        item.status = 'rejected';
        item.reviewedAt = this.now();
        item.decisionReasonKey = reasonKey;
        this.setSubjectVerification(item, 'rejected');
        this.audit('verification.reject', `verification/${itemId}`, reasonKey);
        return item;
      },
    );
  }

  /**
   * Issues a short-lived (60s) document viewing grant. Sensitive: requires
   * reauth within 5 minutes; every grant is audit-logged. The URL is opaque
   * — the console must re-request a grant once it expires.
   */
  async requestDocumentView(
    itemId: string,
    idempotencyKey: string,
    uploadRef?: string,
  ): Promise<DocumentViewGrant> {
    await this.gate();
    this.requireSensitive('verification.view_document');
    return this.idempotent(
      `verification.view_document:${itemId}`,
      idempotencyKey,
      uploadRef ?? '',
      () => {
        const item = this.db.verificationQueue[itemId];
        if (!item) throw new AppError(ErrorCodes.unknown);
        if (uploadRef !== undefined && !item.uploadRefs?.includes(uploadRef)) {
          throw new AppError(ErrorCodes.sentAgain);
        }
        const grant: DocumentViewGrant = {
          itemId,
          uploadRef: uploadRef ?? item.uploadRefs?.[0],
          viewToken: globalThis.crypto.randomUUID(),
          url: `https://docs.suskii.invalid/v/${globalThis.crypto.randomUUID()}`,
          expiresAt: new Date(this.now().getTime() + DOCUMENT_VIEW_TTL_MS),
        };
        this.db.documentViewGrants[grant.viewToken] = grant;
        this.audit('verification.view_document', `verification/${itemId}`);
        return grant;
      },
    );
  }

  /**
   * What the person typed for a step. Sensitive in the same way a document is: reauth within
   * five minutes, and every read is audit-logged. Null when the step has no typed answer.
   */
  async getStepDetails(itemId: string): Promise<StepDetailField[] | null> {
    await this.gate();
    this.requireSensitive('verification.view_document');
    const item = this.db.verificationQueue[itemId];
    if (!item) throw new AppError(ErrorCodes.unknown);
    this.audit('verification.view_document', `verification/${itemId}/details`);
    if (item.stepKind !== 'government_id') return null;
    return [
      { key: 'id_type', value: 'nin' },
      { key: 'id_number', value: '12345678901' },
      { key: 'issuing_country', value: item.country },
    ];
  }

  /** Server-side check the document service would perform on the token. */
  async validateDocumentView(viewToken: string): Promise<DocumentViewGrant> {
    await this.gate();
    this.requirePermission('verification.view_document');
    const grant = this.db.documentViewGrants[viewToken];
    if (!grant) throw new AppError(ErrorCodes.unknown);
    if (grant.expiresAt.getTime() <= this.now().getTime()) {
      delete this.db.documentViewGrants[viewToken];
      throw new AppError(ErrorCodes.sessionExpired);
    }
    return grant;
  }

  /** admin_business_profile: masked identifiers, contacts and purpose, scoped by country. */
  async getBusinessProfile(organizationId: string): Promise<BusinessProfile> {
    await this.gate();
    const admin = this.requirePermission('verification.read');
    const profile = this.db.businessProfiles[organizationId];
    if (profile && this.inScope(admin, profile.country)) return profile;
    const business = this.db.businesses[organizationId];
    if (!business || !this.inScope(admin, business.country)) {
      throw new AppError('ERR_ORGANIZATION_NOT_FOUND');
    }
    // A seeded business with no profile: what the directory knows, nothing invented.
    return {
      organizationId,
      legalName: business.name,
      country: business.country,
      registrationMasked: maskIdentifier(business.registrationNumber),
      isCustomer: false,
      isProvider: business.providerIds.length > 0,
      verificationStatus: business.verificationStatus,
      createdAt: business.joinedAt,
      onboardedByAdmin: false,
      memberCount: business.providerIds.length,
    };
  }

  private requireReviewable(
    itemId: string,
    seen: VerificationQueueItem | undefined,
  ): VerificationQueueItem {
    const item = this.db.verificationQueue[itemId];
    if (!item) throw new AppError(ErrorCodes.unknown);
    if (seen && sentAgainSince(seen, item)) throw new AppError(ErrorCodes.sentAgain);
    if (item.status === 'approved' || item.status === 'rejected') {
      throw new AppError(ErrorCodes.alreadyReviewed);
    }
    if (item.status !== 'in_review') throw new AppError(ErrorCodes.invalidState);
    return item;
  }

  private setSubjectVerification(
    item: VerificationQueueItem,
    status: 'verified' | 'rejected',
  ): void {
    switch (item.subjectType) {
      case 'user': {
        const s = this.db.users[item.subjectId];
        if (s) s.verificationStatus = status;
        break;
      }
      case 'provider': {
        const s = this.db.providers[item.subjectId];
        if (s) s.verificationStatus = status;
        break;
      }
      case 'business': {
        const s = this.db.businesses[item.subjectId];
        if (s) s.verificationStatus = status;
        break;
      }
      case 'worker': {
        const s = this.db.workers[item.subjectId];
        if (s) s.verificationStatus = status;
        break;
      }
      case 'vehicle': {
        const s = this.db.vehicles[item.subjectId];
        if (s) s.verificationStatus = status;
        break;
      }
    }
  }
}

/** The last three characters, the rest as dots — how the server masks an identifier. */
export function maskIdentifier(value: string): string {
  const v = value.trim();
  if (v.length <= 3) return '•••';
  return `${'•'.repeat(Math.min(v.length - 3, 6))}${v.slice(-3)}`;
}
