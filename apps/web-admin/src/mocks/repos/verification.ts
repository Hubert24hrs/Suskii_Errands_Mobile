// Verification queues: claim / approve / reject, plus opening a document
// (role-gated, reauth-gated, audit-logged). Everybody's ID is two steps that are decided one by one,
// with the refusals of get_kyc_step_payload, decide_kyc_step, reopen_kyc_step and kyc_decided_steps.

import { AppError, ErrorCodes } from '../errors';
import { STEP_KIND_OF_HALF, serverTime, type MockId, type MockKycStep } from '../idData';
import type {
  AdminUser,
  BusinessProfile,
  DecidedStep,
  IdCase,
  IdHalf,
  IdHalfName,
  IdStepIds,
  OpenedDocument,
  OpenedFile,
  OpenedId,
  StepDetailField,
  VerificationKind,
  VerificationQueueItem,
  VerificationQueueStatus,
} from '../types';
import { isSuperAdmin } from '../../lib/access';
import {
  DECIDED_PAGE,
  idChangedSince,
  idDecidedSince,
  idHalfOf,
  suspendedNow,
} from '../../lib/idCase';
import type { IdDecisionCalls } from '../../lib/idDecisions';
import { ID_REASONS, KYC_REJECTION_KEYS, canBeTakenBack } from '../../lib/kycReasons';
import { sentAgainSince } from '../../lib/supabase/verificationMappers';
import { MockRepo } from './base';

const HALVES: readonly IdHalfName[] = ['number', 'photo'];
const DECIDED_MS = 90 * 86_400_000;

/** A plain placeholder card, so the demo has a document to look at. */
function placeholder(): Blob {
  const svg =
    `<svg xmlns="http://www.w3.org/2000/svg" width="640" height="400" viewBox="0 0 640 400">` +
    `<rect width="640" height="400" rx="24" fill="hsl(150,30%,85%)"/>` +
    `<rect x="40" y="90" width="170" height="210" rx="12" fill="hsl(150,20%,60%)"/>` +
    `<text x="250" y="130" font-family="sans-serif" font-size="28">Specimen ID</text></svg>`;
  return new Blob([svg], { type: 'image/svg+xml' });
}

export interface VerificationFilter {
  kind?: VerificationKind;
  status?: VerificationQueueStatus;
  country?: string;
}

export class MockVerificationRepository extends MockRepo implements IdDecisionCalls {
  /** What waits. A business that was decided stays, because no other list has it. */
  async listQueue(filter?: VerificationFilter): Promise<VerificationQueueItem[]> {
    await this.gate();
    const admin = this.requirePermission('verification.read');
    const others = Object.values(this.db.verificationQueue).filter(
      (item) => item.subjectType === 'business' || !isDecided(item),
    );
    return [...this.idItems(), ...others].filter((item) => {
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
      this.decidedNow(item);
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
        this.decidedNow(item);
        item.decisionReasonKey = reasonKey;
        this.setSubjectVerification(item, 'rejected');
        this.audit('verification.reject', `verification/${itemId}`, reasonKey);
        return item;
      },
    );
  }

  /** Sensitive: requires reauth within 5 minutes, and every opening is audit-logged. */
  async requestDocumentView(
    itemId: string,
    idempotencyKey: string,
    uploadRef?: string,
  ): Promise<OpenedDocument> {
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
        this.audit('verification.view_document', `verification/${itemId}`);
        return { itemId, uploadRef: uploadRef ?? item.uploadRefs?.[0], file: placeholder() };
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
    if (item.stepKind !== 'guarantor') return null;
    this.audit('verification.view_document', `verification/${itemId}/details`);
    return [
      { key: 'name', value: 'Grace Wambui' },
      { key: 'phone_e164', value: '+254702000099' },
      { key: 'relationship', value: 'Aunt' },
    ];
  }

  // --- One person's ID -----------------------------------------------------

  /** Writes down what it hands out, once for each time it is asked, as the server does. */
  async openId(
    personId: string,
    steps: IdStepIds,
    { recheck = false }: { recheck?: boolean } = {},
  ): Promise<OpenedId | null> {
    await this.gate();
    const admin = this.requireSensitive('verification.view_document');
    const id = this.requireId(admin, steps.photo ?? steps.number);
    const reason = recheck ? 'kyc_recheck' : 'kyc_review';
    // Opened from the number's step, a number that was let go is nothing at all.
    if (!id.onFile && steps.photo === undefined) return null;
    if (id.onFile) this.audit('kyc.payload_access', `${personId}:government_id`, reason);
    if (id.onFile?.firstName) this.audit('kyc.payload_access', `${personId}:id_details`, reason);
    const { onAnotherAccount = false, ...details } = id.onFile ?? {};
    const uploadRef = id.photo?.uploadRefs[0];
    return {
      idCase: {
        personId,
        number: id.number ? halfOf(id.number) : null,
        photo: id.photo ? { ...halfOf(id.photo), uploadRefs: [...id.photo.uploadRefs] } : null,
        numberOnFile: id.onFile !== undefined,
        numberOnAnotherAccount: onAnotherAccount,
        suspendedUntil: this.suspendedUntil(personId),
      },
      details: id.onFile ? (details as OpenedId['details']) : null,
      file: uploadRef === undefined ? null : this.opened(uploadRef, reason),
    };
  }

  async openIdFile(
    uploadRef: string,
    { recheck = false }: { recheck?: boolean } = {},
  ): Promise<OpenedFile> {
    await this.gate();
    const admin = this.requireSensitive('verification.view_document');
    const id = Object.values(this.db.ids).find((one) => one.photo?.uploadRefs.includes(uploadRef));
    if (!id || !this.inScope(admin, id.country)) throw new AppError(ErrorCodes.permissionDenied);
    return this.opened(uploadRef, recheck ? 'kyc_recheck' : 'kyc_review');
  }

  async listDecided(before?: string): Promise<DecidedStep[]> {
    await this.gate();
    const admin = this.requirePermission('verification.read');
    const since = serverTime(new Date(this.now().getTime() - DECIDED_MS));
    return this.decidedSteps()
      .filter((step) => this.inScope(admin, step.country))
      .filter(
        (step) =>
          step.reviewedAt > since ||
          // An officer may not take the number back before the suspension is over.
          (step.decision === 'approved' && this.wasSuspendedLately(step.personId)),
      )
      .filter(({ reviewedAt }) => before === undefined || reviewedAt < before)
      .sort((a, b) => b.reviewedAt.localeCompare(a.reviewedAt))
      .slice(0, DECIDED_PAGE)
      .map((step) =>
        isNumber(step) && step.decision === 'approved'
          ? { ...step, suspendedUntil: this.suspendedUntil(step.personId) }
          : step,
      );
  }

  async checkIdUnchanged(seen: IdCase, deciding: IdHalfName): Promise<void> {
    await this.gate();
    const theirs = this.idItems().filter((item) => item.subjectId === seen.personId);
    if (idChangedSince(seen, theirs)) throw new AppError(ErrorCodes.sentAgain);
    if (idDecidedSince(seen, deciding, theirs, false)) throw new AppError('ERR_ILLEGAL_TRANSITION');
  }

  async approveIdHalf(seen: IdCase, half: IdHalfName, idempotencyKey: string): Promise<void> {
    await this.checkIdUnchanged(seen, half);
    await this.decideIdHalf(seen, half, idempotencyKey, 'verified');
  }

  async rejectIdHalf(
    seen: IdCase,
    half: IdHalfName,
    reason: string,
    idempotencyKey: string,
  ): Promise<void> {
    await this.checkIdUnchanged(seen, half);
    await this.decideIdHalf(seen, half, idempotencyKey, 'rejected', keyOfReason(reason));
  }

  async beforeTakingBack(personId: string): Promise<Date | undefined> {
    await this.gate();
    this.requireSensitive('verification.take_back');
    return this.suspendedUntil(personId);
  }

  async takeBack(
    stepId: string,
    reviewedAt: string,
    reason: string,
    idempotencyKey: string,
  ): Promise<void> {
    await this.gate();
    const admin = this.requireSensitive('verification.take_back');
    if (!(ID_REASONS as readonly string[]).includes(reason)) {
      throw new AppError(ErrorCodes.invalidArgument, { details: 'reason_key' });
    }
    await this.idempotent('reopen_kyc_step', idempotencyKey, `${stepId}:${reason}:${reviewedAt}`, () => {
      const listed = this.decidedSteps().find((step) => step.stepId === stepId);
      if (listed && !this.inScope(admin, listed.country)) throw new AppError(ErrorCodes.permissionDenied);
      if (listed && !canBeTakenBack(listed.stepKind)) throw new AppError('ERR_KYC_STEP_INVALID');
      if (!listed || listed.decision !== 'approved' || listed.reviewedAt !== reviewedAt) {
        throw new AppError(ErrorCodes.decidedAgain);
      }
      if (
        isNumber(listed) &&
        this.suspendedUntil(listed.personId) &&
        !isSuperAdmin(admin.roles ?? [admin.role])
      ) {
        throw new AppError(ErrorCodes.numberKept);
      }
      const item = this.db.verificationQueue[stepId];
      if (item) {
        item.status = 'rejected';
        item.decisionReasonKey = reason;
        this.decidedNow(item);
      } else {
        this.settle(this.requireId(admin, stepId), stepId, 'rejected', keyOfReason(reason));
      }
      this.audit('kyc.reopen_step', stepId, keyOfReason(reason));
    });
  }

  async ownApprovalOf(stepId: string): Promise<string | null> {
    await this.gate();
    const admin = this.requirePermission('verification.read');
    const step = Object.values(this.db.ids)
      .flatMap(({ number, photo }) => [number, photo])
      .find((one) => one?.id === stepId);
    if (!step?.reviewedAt || step.reviewerId !== admin.id) throw new AppError(ErrorCodes.decidedAgain);
    return step.status === 'verified' ? step.reviewedAt : null;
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

  private async decideIdHalf(
    seen: IdCase,
    half: IdHalfName,
    idempotencyKey: string,
    status: 'verified' | 'rejected',
    reasonKey?: string,
  ): Promise<void> {
    await this.gate();
    const admin = this.requirePermission('verification.review');
    const stepId = seen[half]?.stepId;
    await this.idempotent('decide_kyc_step', idempotencyKey, `${stepId}:${status}`, () => {
      const id = this.requireId(admin, stepId);
      if (id[half]?.status !== 'in_review') throw new AppError(ErrorCodes.alreadyReviewed);
      if (half === 'number' && status === 'verified') {
        if (!id.onFile) throw new AppError('ERR_KYC_STEP_INVALID');
        if (id.photo?.status !== 'in_review' && id.photo?.status !== 'verified') {
          throw new AppError('ERR_KYC_INCOMPLETE');
        }
      }
      this.settle(id, stepId!, status, reasonKey);
      this.audit('kyc.decide_step', stepId!, reasonKey);
    });
  }

  /** What every decision about an ID does: the step, the number that is let go, and the standing. */
  private settle(
    id: MockId,
    stepId: string,
    status: 'verified' | 'rejected',
    reasonKey?: string,
  ): void {
    const half = HALVES.find((name) => id[name]?.id === stepId)!;
    Object.assign(id[half]!, {
      status,
      reasonKey,
      reviewedAt: serverTime(this.now()),
      reviewerId: this.currentAdmin.id,
    });
    if (half === 'number' && status === 'rejected') delete id.onFile;
    const both = [id.number?.status, id.photo?.status];
    const standing = both.every((one) => one === 'verified')
      ? 'verified'
      : both.includes('rejected')
        ? 'rejected'
        : 'in_review';
    const person = this.db.providers[id.personId] ?? this.db.users[id.personId];
    if (person) person.verificationStatus = standing;
  }

  private suspendedUntil(personId: string): Date | undefined {
    const suspendedUntil = this.db.providers[personId]?.suspension?.until;
    return suspendedNow({ suspendedUntil }, this.now().getTime());
  }

  /** Now, or no longer than 90 days ago. One that was lifted early is in the audit log alone. */
  private wasSuspendedLately(personId: string): boolean {
    const since = this.now().getTime() - DECIDED_MS;
    const until = this.db.providers[personId]?.suspension?.until;
    return (
      (until !== undefined && until.getTime() > since) ||
      this.db.auditLog.some(
        ({ action, target, at }) =>
          action === 'directory.unsuspend' &&
          target === `provider/${personId}` &&
          at.getTime() > since,
      )
    );
  }

  private requireId(admin: AdminUser, stepId: string | undefined): MockId {
    const id = Object.values(this.db.ids).find((one) =>
      HALVES.some((half) => one[half] !== undefined && one[half].id === stepId),
    );
    if (!id) throw new AppError('ERR_KYC_STEP_INVALID');
    if (!this.inScope(admin, id.country)) throw new AppError(ErrorCodes.permissionDenied);
    return id;
  }

  private opened(uploadRef: string, reason: string): OpenedFile {
    this.audit('kyc.document_access', uploadRef, reason);
    return { uploadRef, blob: placeholder() };
  }

  /** The halves that wait, as `kyc_review_queue` lists them: the number's row names the photo's files,
   * whatever was decided about the photo. */
  private idItems(): VerificationQueueItem[] {
    return Object.values(this.db.ids)
      .flatMap((id) =>
        HALVES.flatMap((half) => {
          const step = id[half];
          if (step?.status !== 'in_review') return [];
          return {
            id: step.id,
            kind: 'id_document' as const,
            stepKind: STEP_KIND_OF_HALF[half],
            subjectType: 'provider' as const,
            subjectId: id.personId,
            subjectName: id.personName,
            country: id.country,
            submittedAt: new Date(step.submittedAt),
            status: 'in_review' as const,
            priority: step.attempts > 1 ? ('high' as const) : ('normal' as const),
            uploadRefs: [...(id.photo?.uploadRefs ?? [])],
          };
        }),
      )
      .sort((a, b) => a.submittedAt.getTime() - b.submittedAt.getTime());
  }

  private decidedSteps(): DecidedStep[] {
    const reviewer = (id: string | undefined) => this.db.adminUsers[id ?? '']?.name;
    const ids = Object.values(this.db.ids).flatMap((id) =>
      HALVES.flatMap((half): DecidedStep[] => {
        const step = id[half];
        if (!step?.reviewedAt || (step.status !== 'verified' && step.status !== 'rejected')) return [];
        return [
          {
            stepId: step.id,
            personId: id.personId,
            personName: id.personName,
            country: id.country,
            stepKind: STEP_KIND_OF_HALF[half],
            decision: step.status === 'verified' ? 'approved' : 'rejected',
            reasonKey: step.reasonKey,
            reviewerName: reviewer(step.reviewerId),
            reviewedAt: step.reviewedAt,
          },
        ];
      }),
    );
    const others = Object.values(this.db.verificationQueue)
      .filter((item) => isDecided(item) && item.stepKind !== undefined)
      .map(
        (item): DecidedStep => ({
          stepId: item.id,
          personId: item.subjectId,
          personName: item.subjectName,
          country: item.country,
          stepKind: item.stepKind!,
          decision: item.status === 'approved' ? 'approved' : 'rejected',
          reasonKey: item.decisionReasonKey ? keyOfReason(item.decisionReasonKey) : undefined,
          reviewerName: reviewer(item.claimedByAdminId),
          reviewedAt: this.decidedAt(item),
        }),
      );
    return [...ids, ...others];
  }

  private decidedNow(item: VerificationQueueItem): void {
    item.reviewedAt = this.now();
    item.claimedByAdminId = this.currentAdmin.id;
    this.times.set(item, serverTime(item.reviewedAt));
  }

  /** The same text each time it is asked for, as in a row of the database. */
  private readonly times = new WeakMap<VerificationQueueItem, string>();
  private decidedAt(item: VerificationQueueItem): string {
    const known = this.times.get(item) ?? serverTime(item.reviewedAt ?? item.submittedAt);
    this.times.set(item, known);
    return known;
  }

  private requireReviewable(
    itemId: string,
    seen: VerificationQueueItem | undefined,
  ): VerificationQueueItem {
    const item = this.db.verificationQueue[itemId];
    if (!item) throw new AppError(ErrorCodes.unknown);
    if (seen && sentAgainSince(seen, item)) throw new AppError(ErrorCodes.sentAgain);
    if (isDecided(item)) throw new AppError(ErrorCodes.alreadyReviewed);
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

const isNumber = (step: DecidedStep): boolean => idHalfOf(step.stepKind) === 'number';

const isDecided = (item: VerificationQueueItem): boolean =>
  item.status === 'approved' || item.status === 'rejected';

const keyOfReason = (reason: string): string => KYC_REJECTION_KEYS[reason] ?? 'kycRejectOther';

function halfOf(step: MockKycStep): IdHalf {
  return {
    stepId: step.id,
    status: step.status,
    reasonKey: step.reasonKey,
    submittedAt: new Date(step.submittedAt),
    reviewedAt: step.reviewedAt,
  };
}

/** The last three characters, the rest as dots — how the server masks an identifier. */
export function maskIdentifier(value: string): string {
  const v = value.trim();
  if (v.length <= 3) return '•••';
  return `${'•'.repeat(Math.min(v.length - 3, 6))}${v.slice(-3)}`;
}
