// The verification queues: KYC steps waiting for an officer (kyc_review_queue) and
// businesses waiting for a decision (business_verification_queue). There is no
// claim on the backend — a step in the queue is already in review, and the
// no-self-review rule is the server's — so claim() is a no-op that returns the item.

import { AppError, ErrorCodes, isAppError } from '@/mocks/errors';
import type { VerificationFilter } from '@/mocks/repositories';
import type {
  BusinessProfile,
  DocumentViewGrant,
  StepDetailField,
  VerificationQueueItem,
} from '@/mocks/types';

import { SupabaseAdminRepo } from './base';
import { SupabaseGateway, type Row } from './gateway';
import { mapBusinessProfile } from './onboardingMappers';
import {
  KIND_OF_STEP,
  mapStepDetails,
  sentAgainSince,
  withRememberedDecisions,
  withSiblingDocuments,
} from './verificationMappers';

/** The most rows either queue is asked for. */
const QUEUE_LIMIT = 200;

const PROVIDER_STEPS = new Set([
  'provider_facial',
  'government_id',
  'id_document_capture',
  'police_clearance',
  'address',
  'guarantor',
  'credentials',
  'payout_account',
  'vehicle_documents',
]);

/**
 * The console's rejection reasons, as the keys the apps localise. A rejection the user
 * cannot read is a rejection they cannot act on (audit 2026-10-13, Z.10).
 */
export const KYC_REJECTION_KEYS: Record<string, string> = {
  docUnreadable: 'kycRejectDocUnreadable',
  docExpired: 'kycRejectDocExpired',
  mismatch: 'kycRejectMismatch',
  failedLiveness: 'kycRejectFailedLiveness',
  other: 'kycRejectOther',
};

const BUSINESS_REJECTION_KEYS: Record<string, string> = {
  docUnreadable: 'business_doc_unreadable',
  docExpired: 'business_doc_expired',
  mismatch: 'business_details_mismatch',
  failedLiveness: 'business_details_mismatch',
  other: 'business_rejected_other',
};

export class SupabaseVerificationRepository extends SupabaseAdminRepo {
  /** Items decided in this session, so a drawer left open still shows the outcome. */
  private readonly decided = new Map<string, VerificationQueueItem>();
  /** Keys a business decision has gone out under, whether or not its answer came back. */
  private readonly businessKeys = new Set<string>();
  private readonly grants = new Map<string, DocumentViewGrant>();

  async listQueue(filter?: VerificationFilter): Promise<VerificationQueueItem[]> {
    const [steps, businesses] = await Promise.all([
      this.gw.rpcRows('kyc_review_queue', { p_limit: QUEUE_LIMIT }),
      this.gw.rpcRows('business_verification_queue', { p_limit: QUEUE_LIMIT }),
    ]);
    const names = await this.names(steps.map((s) => s['user_id']));
    const live = [
      ...steps.map((row) => this.stepItem(row, names)),
      ...businesses.map((row) => this.businessItem(row)),
    ];
    // The server puts the ID photo on the ID number's row. Borrowing it here as well keeps the
    // two together on a backend that does not do so yet, a photo decided in this tab included.
    return withSiblingDocuments(withRememberedDecisions(live, this.decided)).filter((item) => {
      if (filter?.kind && item.kind !== filter.kind) return false;
      if (filter?.status && item.status !== filter.status) return false;
      if (filter?.country && item.country !== filter.country) return false;
      return true;
    });
  }

  /** What the page opens came from the queue, so one that is not in it any more has been decided. */
  async getItem(itemId: string): Promise<VerificationQueueItem> {
    const item = (await this.listQueue()).find((i) => i.id === itemId);
    if (!item) throw new AppError(ErrorCodes.alreadyReviewed);
    return item;
  }

  async claim(itemId: string, _idempotencyKey: string): Promise<VerificationQueueItem> {
    return this.getItem(itemId);
  }

  /** `seen` is the item as the officer had it on screen: only what they looked at is decided. */
  async approve(
    itemId: string,
    idempotencyKey: string,
    seen?: VerificationQueueItem,
  ): Promise<VerificationQueueItem> {
    const { item, waiting } = await this.toDecide(itemId, seen);
    if (item.subjectType === 'business') {
      await this.decideBusiness(item, waiting, idempotencyKey, true);
    } else {
      await this.decideStep(item, idempotencyKey, 'approved');
    }
    return this.markDecided(item, 'approved');
  }

  async reject(
    itemId: string,
    reasonKey: string,
    idempotencyKey: string,
    seen?: VerificationQueueItem,
  ): Promise<VerificationQueueItem> {
    const { item, waiting } = await this.toDecide(itemId, seen);
    if (item.subjectType === 'business') {
      const reason = BUSINESS_REJECTION_KEYS[reasonKey] ?? 'business_rejected_other';
      await this.decideBusiness(item, waiting, idempotencyKey, false, reason);
    } else {
      const reason = KYC_REJECTION_KEYS[reasonKey] ?? 'kycRejectOther';
      await this.decideStep(item, idempotencyKey, 'rejected', reason);
    }
    return this.markDecided(item, 'rejected', reasonKey);
  }

  /**
   * A 60-second link to one document. The Edge Function runs request_document_access as
   * the officer first, so the database audits the read before any URL exists. Without
   * `uploadRef` it opens the newest one.
   */
  async requestDocumentView(
    itemId: string,
    _idempotencyKey: string,
    uploadRef?: string,
  ): Promise<DocumentViewGrant> {
    await this.requireRecentMfa('verification.view_document');
    const item = await this.getItem(itemId);
    const refs = item.uploadRefs ?? [];
    if (uploadRef !== undefined && !refs.includes(uploadRef)) {
      throw new AppError(ErrorCodes.sentAgain);
    }
    const ref = uploadRef ?? refs[0];
    if (!ref) throw new AppError(ErrorCodes.notFound);
    const response = await this.gw.invoke('kyc-document-url', {
      upload_ref: ref,
      reason_code: 'kyc_review',
    });
    const grant: DocumentViewGrant = {
      itemId,
      viewToken: ref,
      uploadRef: ref,
      url: String(response['url']),
      expiresAt: SupabaseGateway.asTimestamp(response['expires_at']),
    };
    this.grants.set(grant.viewToken, grant);
    return grant;
  }

  /**
   * What the person typed for a step: the ID type and number, an address, a guarantor. The
   * server asks for a second factor in the last five minutes and writes the read down before it
   * answers (get_kyc_step_payload). Null when nothing is on file.
   */
  async getStepDetails(itemId: string): Promise<StepDetailField[] | null> {
    await this.requireRecentMfa('verification.view_document');
    const item = await this.getItem(itemId);
    if (item.subjectType === 'business') throw new AppError(ErrorCodes.notFound);
    return mapStepDetails(
      await this.gw.rpc('get_kyc_step_payload', {
        p_step_id: item.id,
        p_reason_code: 'kyc_review',
      }),
    );
  }

  async validateDocumentView(viewToken: string): Promise<DocumentViewGrant> {
    const grant = this.grants.get(viewToken);
    if (!grant) throw new AppError(ErrorCodes.notFound);
    if (grant.expiresAt.getTime() <= Date.now()) {
      this.grants.delete(viewToken);
      throw new AppError(ErrorCodes.sessionExpired);
    }
    return grant;
  }

  /** Company details for a business in the queue: masked identifiers, contacts, purpose. */
  async getBusinessProfile(organizationId: string): Promise<BusinessProfile> {
    return mapBusinessProfile(
      await this.gw.rpc('admin_business_profile', { p_organization_id: organizationId }),
    );
  }

  /**
   * What the officer looked at, and whether it still waits. One that has left the queue has been
   * decided, and it may have been by this very press, with the answer lost on the way back.
   */
  private async toDecide(
    itemId: string,
    seen: VerificationQueueItem | undefined,
  ): Promise<{ item: VerificationQueueItem; waiting: boolean }> {
    const queue = await this.listQueue();
    const item = queue.find((i) => i.id === itemId);
    if (item) {
      if (seen && sentAgainSince(seen, item)) throw new AppError(ErrorCodes.sentAgain);
      return { item, waiting: item.status === 'in_review' };
    }
    if (!seen) throw new AppError(ErrorCodes.alreadyReviewed);
    // A full queue cannot tell a decided step from one that was sent again and now waits at the end.
    const steps = queue.filter((i) => i.status === 'in_review' && i.subjectType !== 'business');
    if (seen.subjectType !== 'business' && steps.length >= QUEUE_LIMIT) {
      throw new AppError('ERR_ILLEGAL_TRANSITION');
    }
    return { item: seen, waiting: false };
  }

  /** The server knows the key of a decision it has recorded, and refuses a step decided under another. */
  private async decideStep(
    item: VerificationQueueItem,
    idempotencyKey: string,
    decision: 'approved' | 'rejected',
    reasonKey?: string,
  ): Promise<void> {
    try {
      await this.gw.rpc('decide_kyc_step', {
        p_idempotency_key: idempotencyKey,
        p_step_id: item.id,
        p_decision: decision,
        p_reason_key: reasonKey,
      });
    } catch (e) {
      throw isAppError(e, 'ERR_ILLEGAL_TRANSITION') ? new AppError(ErrorCodes.alreadyReviewed) : e;
    }
  }

  /**
   * decide_business_verification does not ask whether the business still waits, so a press that
   * comes too late would undo somebody else's decision. A business that has left the queue is only
   * looked up: it stands as this press asked when it went out before, or somebody else decided it.
   */
  private async decideBusiness(
    item: VerificationQueueItem,
    waiting: boolean,
    idempotencyKey: string,
    approve: boolean,
    reasonKey?: string,
  ): Promise<void> {
    if (!waiting) {
      const { verificationStatus } = await this.getBusinessProfile(item.subjectId);
      const asAsked = verificationStatus === (approve ? 'verified' : 'rejected');
      if (this.businessKeys.has(idempotencyKey) && asAsked) return;
      throw new AppError(ErrorCodes.alreadyReviewed);
    }
    this.businessKeys.add(idempotencyKey);
    await this.gw.rpc('decide_business_verification', {
      p_idempotency_key: idempotencyKey,
      p_organization_id: item.subjectId,
      p_approve: approve,
      p_reason_key: reasonKey,
    });
  }

  private stepItem(row: Row, names: Map<string, string>): VerificationQueueItem {
    const stepKind = String(row['kind']);
    return {
      id: String(row['step_id']),
      kind: KIND_OF_STEP[stepKind] ?? 'provider_details',
      stepKind,
      subjectType: PROVIDER_STEPS.has(stepKind) ? 'provider' : 'user',
      subjectId: String(row['user_id']),
      subjectName: SupabaseAdminRepo.nameOf(names, row['user_id']),
      country: String(row['country_code'] ?? ''),
      submittedAt: SupabaseGateway.asTimestamp(row['submitted_at']),
      status: 'in_review',
      // A resubmission has already waited once.
      priority: Number(row['attempt_count'] ?? 1) > 1 ? 'high' : 'normal',
      uploadRefs: Array.isArray(row['upload_refs']) ? (row['upload_refs'] as string[]) : [],
    };
  }

  private businessItem(row: Row): VerificationQueueItem {
    const id = String(row['organization_id']);
    return {
      id: `org:${id}`,
      kind: 'business_document',
      subjectType: 'business',
      subjectId: id,
      subjectName: String(row['legal_name'] ?? ''),
      country: String(row['country_code'] ?? ''),
      submittedAt: SupabaseGateway.asTimestamp(row['created_at']),
      status: 'in_review',
      priority: 'normal',
      uploadRefs: [],
    };
  }

  private markDecided(
    item: VerificationQueueItem,
    status: 'approved' | 'rejected',
    reasonKey?: string,
  ): VerificationQueueItem {
    const decided: VerificationQueueItem = {
      ...item,
      status,
      reviewedAt: new Date(),
      decisionReasonKey: reasonKey,
    };
    this.decided.set(item.id, decided);
    return decided;
  }
}
