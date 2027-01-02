// The verification queues: KYC steps waiting for an officer (kyc_review_queue) and
// businesses waiting for a decision (business_verification_queue). There is no
// claim on the backend — a step in the queue is already in review, and the
// no-self-review rule is the server's — so claim() is a no-op that returns the item.

import { AppError, ErrorCodes, isAppError } from '@/mocks/errors';
import type { VerificationFilter } from '@/mocks/repositories';
import type {
  BusinessProfile,
  DecidedStep,
  IdCase,
  IdHalfName,
  IdStepIds,
  OpenedDocument,
  OpenedFile,
  OpenedId,
  StepDetailField,
  VerificationQueueItem,
} from '@/mocks/types';

import {
  DECIDED_PAGE,
  QUEUE_LIMIT,
  idChangedSince,
  idDecidedSince,
  idHalfOf,
  suspendedNow,
} from '../idCase';
import type { IdDecisionCalls } from '../idDecisions';
import { KYC_REJECTION_KEYS } from '../kycReasons';
import { SupabaseAdminRepo } from './base';
import { SupabaseGateway, type Row } from './gateway';
import { mapBusinessProfile } from './onboardingMappers';
import {
  KIND_OF_STEP,
  mapDecidedStep,
  mapIdPayload,
  mapStepDetails,
  sentAgainSince,
  withRememberedDecisions,
} from './verificationMappers';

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

const keyOfReason = (reason: string): string => KYC_REJECTION_KEYS[reason] ?? 'kycRejectOther';

/** What the access log says beside each thing an officer opens: whether it was there to be decided. */
const accessReason = (recheck: boolean): string => (recheck ? 'kyc_recheck' : 'kyc_review');

const BUSINESS_REJECTION_KEYS: Record<string, string> = {
  docUnreadable: 'business_doc_unreadable',
  docExpired: 'business_doc_expired',
  mismatch: 'business_details_mismatch',
  failedLiveness: 'business_details_mismatch',
  other: 'business_rejected_other',
};

export class SupabaseVerificationRepository extends SupabaseAdminRepo implements IdDecisionCalls {
  /** Businesses decided in this session. The list of decisions has steps only, so they stay in their
   * own list, with what came of them. */
  private readonly decided = new Map<string, VerificationQueueItem>();
  /** Keys a business decision has gone out under, whether or not its answer came back. */
  private readonly businessKeys = new Set<string>();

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
    return withRememberedDecisions(live, this.decided).filter((item) => {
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
      await this.decideStep(item.id, idempotencyKey, 'approved');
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
      await this.decideStep(item.id, idempotencyKey, 'rejected', keyOfReason(reasonKey));
    }
    return this.markDecided(item, 'rejected', reasonKey);
  }

  /**
   * One document. The Edge Function runs request_document_access as the officer first, so the
   * database audits the read before any link exists, and that link lasts 60 seconds. The page
   * gets the file and never the link (gateway.privateFileAt). Without `uploadRef` it opens the
   * newest one.
   */
  async requestDocumentView(
    itemId: string,
    _idempotencyKey: string,
    uploadRef?: string,
  ): Promise<OpenedDocument> {
    await this.requireRecentMfa('verification.view_document');
    const item = await this.getItem(itemId);
    const refs = item.uploadRefs ?? [];
    if (uploadRef !== undefined && !refs.includes(uploadRef)) {
      throw new AppError(ErrorCodes.sentAgain);
    }
    const ref = uploadRef ?? refs[0];
    if (!ref) throw new AppError(ErrorCodes.notFound);
    return { itemId, uploadRef: ref, file: await this.privateDocument(ref, accessReason(false)) };
  }

  private async privateDocument(uploadRef: string, reasonCode: string): Promise<Blob> {
    const response = await this.gw.invoke('kyc-document-url', {
      upload_ref: uploadRef,
      reason_code: reasonCode,
    });
    const file = await this.gw.privateFileAt(String(response['url']));
    if (!file) throw new AppError(ErrorCodes.fileNotOpened);
    return file;
  }

  /**
   * What the person typed for a step: an address, a guarantor, credentials. The server asks for a
   * second factor in the last five minutes and writes the read down before it answers
   * (get_kyc_step_payload). Null when nothing is on file.
   */
  async getStepDetails(itemId: string): Promise<StepDetailField[] | null> {
    await this.requireRecentMfa('verification.view_document');
    const item = await this.getItem(itemId);
    if (item.subjectType === 'business') throw new AppError(ErrorCodes.notFound);
    return mapStepDetails(
      await this.gw.rpc('get_kyc_step_payload', {
        p_step_id: item.id,
        p_reason_code: accessReason(false),
      }),
    );
  }

  // --- One person's ID -----------------------------------------------------

  /**
   * Everything about one person's ID, decided or not, and the first file of its photo. The server
   * writes down the number, the name with the birth date and the photo each time they are handed
   * out, so this is called when an officer opens an ID and at no other time.
   *
   * The photo's step is asked first: the number's step answers nothing once its number is off file.
   * `recheck` says in the access log that nothing was waiting for a decision. Whether the provider is
   * suspended is asked before, so that an opening that fails has not been written down for nothing.
   */
  async openId(
    personId: string,
    steps: IdStepIds,
    { recheck = false }: { recheck?: boolean } = {},
  ): Promise<OpenedId | null> {
    await this.requireRecentMfa('verification.view_document');
    const stepId = steps.photo ?? steps.number;
    if (stepId === undefined) throw new AppError(ErrorCodes.notFound);
    const suspendedUntil = (await this.suspensions([personId])).get(personId);
    const read = mapIdPayload(
      await this.gw.rpc('get_kyc_step_payload', {
        p_step_id: stepId,
        p_reason_code: accessReason(recheck),
      }),
      personId,
    );
    if (read === null) return null;
    const opened = { ...read, idCase: { ...read.idCase, suspendedUntil } };
    const uploadRef = opened.idCase.photo?.uploadRefs[0];
    if (uploadRef === undefined) return { ...opened, file: null };
    try {
      return { ...opened, file: await this.openIdFile(uploadRef, { recheck }) };
    } catch (fileError) {
      // What was typed has been handed out and written down. Asking for it again with the file would
      // be a second opening.
      return { ...opened, file: null, fileError };
    }
  }

  /** One file of an ID's photo, as `requestDocumentView` opens any other document. */
  async openIdFile(
    uploadRef: string,
    { recheck = false }: { recheck?: boolean } = {},
  ): Promise<OpenedFile> {
    await this.requireRecentMfa('verification.view_document');
    return { uploadRef, blob: await this.privateDocument(uploadRef, accessReason(recheck)) };
  }

  /**
   * What was approved or refused in the last 90 days, the newest first. An approval also stays while its
   * provider is suspended and for 90 days after that, however old it is: until then an officer may not
   * take the number back. `before` is the last row's `reviewedAt`.
   */
  async listDecided(before?: string): Promise<DecidedStep[]> {
    const steps = (
      await this.gw.rpcRows('kyc_decided_steps', { p_limit: DECIDED_PAGE, p_before: before })
    ).map(mapDecidedStep);
    const numbers = steps.filter(
      (step) => step.decision === 'approved' && idHalfOf(step.stepKind) === 'number',
    );
    const suspended = await this.suspensions(numbers.map((step) => step.personId));
    return steps.map((step) =>
      numbers.includes(step) ? { ...step, suspendedUntil: suspended.get(step.personId) } : step,
    );
  }

  /** Until when each of these people is suspended as a provider. Staff may read it at any time: it is
   * the row the directory shows, and not a look into somebody's ID. */
  private async suspensions(personIds: readonly string[]): Promise<Map<string, Date>> {
    const rows = await this.gw.selectList('provider_profiles', 'user_id, suspended_until', {
      inColumn: 'user_id',
      inValues: [...new Set(personIds)],
    });
    return new Map(
      rows.flatMap((row): Array<[string, Date]> => {
        const suspendedUntil = SupabaseGateway.asOptionalTimestamp(row['suspended_until']);
        const until = suspendedNow({ suspendedUntil });
        return until ? [[String(row['user_id']), until]] : [];
      }),
    );
  }

  async checkIdUnchanged(seen: IdCase, deciding: IdHalfName): Promise<void> {
    const queue = await this.gw.rpcRows('kyc_review_queue', { p_limit: QUEUE_LIMIT });
    const theirs = queue
      .filter((row) => String(row['user_id']) === seen.personId)
      .map((row) => ({
        id: String(row['step_id']),
        stepKind: String(row['kind']),
        submittedAt: SupabaseGateway.asTimestamp(row['submitted_at']),
        uploadRefs: Array.isArray(row['upload_refs']) ? (row['upload_refs'] as string[]) : [],
      }));
    if (idChangedSince(seen, theirs)) throw new AppError(ErrorCodes.sentAgain);
    if (idDecidedSince(seen, deciding, theirs, queue.length >= QUEUE_LIMIT)) {
      throw new AppError('ERR_ILLEGAL_TRANSITION');
    }
  }

  async approveIdHalf(seen: IdCase, half: IdHalfName, idempotencyKey: string): Promise<void> {
    await this.decideIdHalf(seen, half, idempotencyKey, 'approved');
  }

  async rejectIdHalf(
    seen: IdCase,
    half: IdHalfName,
    reason: string,
    idempotencyKey: string,
  ): Promise<void> {
    await this.decideIdHalf(seen, half, idempotencyKey, 'rejected', keyOfReason(reason));
  }

  async beforeTakingBack(personId: string): Promise<Date | undefined> {
    await this.requireRecentMfa('verification.take_back');
    return (await this.suspensions([personId])).get(personId);
  }

  async takeBack(
    stepId: string,
    reviewedAt: string,
    reason: string,
    idempotencyKey: string,
  ): Promise<void> {
    await this.requireRecentMfa('verification.take_back');
    try {
      await this.gw.rpc('reopen_kyc_step', {
        p_idempotency_key: idempotencyKey,
        p_step_id: stepId,
        p_reason_key: keyOfReason(reason),
        // The very text the server wrote. Through a Date it would lose its microseconds, and the
        // server would know no such approval.
        p_reviewed_at: reviewedAt,
      });
    } catch (e) {
      if (!isAppError(e, 'ERR_ILLEGAL_TRANSITION')) throw e;
      // One code for two refusals, told apart by the detail. Nothing was decided again here: the
      // approval stands, and stays until the suspension is over or a super admin takes it back.
      throw new AppError(e.details === 'suspended' ? ErrorCodes.numberKept : ErrorCodes.decidedAgain);
    }
  }

  async ownApprovalOf(stepId: string): Promise<string | null> {
    const [rows, self] = await Promise.all([
      this.gw.rpcRows('kyc_decided_steps', { p_limit: QUEUE_LIMIT }),
      this.selfId(),
    ]);
    const last = rows.find((row) => String(row['step_id']) === stepId);
    // It was given a moment ago, so it is near the top, unless the step was sent again since.
    if (!last || String(last['reviewer_id']) !== self) throw new AppError(ErrorCodes.decidedAgain);
    return last['decision'] === 'approved' ? String(last['reviewed_at']) : null;
  }

  private async decideIdHalf(
    seen: IdCase,
    half: IdHalfName,
    idempotencyKey: string,
    decision: 'approved' | 'rejected',
    reasonKey?: string,
  ): Promise<void> {
    const step = seen[half];
    if (!step) throw new AppError(ErrorCodes.notFound);
    await this.checkIdUnchanged(seen, half);
    await this.decideStep(step.stepId, idempotencyKey, decision, reasonKey);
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
    stepId: string,
    idempotencyKey: string,
    decision: 'approved' | 'rejected',
    reasonKey?: string,
  ): Promise<void> {
    try {
      await this.gw.rpc('decide_kyc_step', {
        p_idempotency_key: idempotencyKey,
        p_step_id: stepId,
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
    if (item.subjectType === 'business') this.decided.set(item.id, decided);
    return decided;
  }
}
