// Provider-mode mock repositories, mirroring the Dart mock layer
// (packages/suskii_data/lib/src/mock/mock_repositories.dart): the feed, the
// provider's offers and jobs, job execution, KYC, provider tools and the
// business console. The server decides; these simulate its answers.

import { AppError, ErrorCodes } from '../errors';
import type { MockBehavior } from '../behavior';
import type { MockDatabase } from '../fixtures';
import {
  isTerminalJobStatus,
  type BusinessAccount,
  type RegisterBusinessInput,
  type BusinessRole,
  type DemandZone,
  type EarningsGoal,
  type GeoPoint,
  type GoalPeriod,
  type HandoverPinKind,
  type JobEarnings,
  type JobRequest,
  type JobStatus,
  type KycStepInput,
  type KycStepKind,
  type Money,
  type Offer,
  type OfferRequest,
  type OrgInvitation,
  type OrgMember,
  type Organization,
  type PayoutAccountResult,
  type PinVerificationResult,
  type PlaceRef,
  type Proof,
  type ProofKind,
  type ProviderHomeSummary,
  type ProviderInsights,
  type ProviderKycProfile,
  type ProviderOnboardingInput,
  type UnpaidJob,
  type UploadBucket,
  type Vehicle,
} from '../types';
import { doesJob } from '../../lib/jobPeople';
import { MockRepo, isPaidFor, type Unsubscribe } from './base';

/** Open for offers: what the provider feed lists. */
const OPEN_FOR_OFFERS: ReadonlySet<JobStatus> = new Set([
  'published',
  'offers_received',
  'negotiating',
]);

let idCounter = 0;
function mockId(prefix: string): string {
  idCounter += 1;
  return `${prefix}-${Date.now().toString(36)}-${idCounter}`;
}

/**
 * What register_business records beyond `db.organizations` (2026-12-10),
 * keyed by organization id. The registration number is kept whole here only
 * so a second registration can be matched; it is shown masked, as the server does.
 */
interface MockBusinessRecord {
  registrationNumber: string;
  taxId?: string;
  isCustomer: boolean;
  isProvider: boolean;
  details: Omit<RegisterBusinessInput, 'purpose' | 'legalName' | 'registrationNumber' | 'taxId'>;
}
const businessRecords: Record<string, MockBusinessRecord> = {};
const PHONE = /^\+?[0-9]{7,15}$/;
const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;

function maskTail(value: string | undefined): string | undefined {
  if (!value) return undefined;
  return `•••${value.slice(-3)}`;
}

export class MockProviderRepository extends MockRepo {
  constructor(db: MockDatabase, behavior: MockBehavior) {
    super(db, behavior);
  }

  /** What `provider_feed` tells before the payment: no customer, no address, and points rounded to
   * two decimals, about a kilometre. */
  private asFeedRow(request: JobRequest): JobRequest {
    const about = ({ point }: PlaceRef): PlaceRef => ({
      label: '',
      point: point && {
        latitude: Math.round(point.latitude * 100) / 100,
        longitude: Math.round(point.longitude * 100) / 100,
      },
    });
    return {
      id: request.id,
      customerId: '',
      categoryId: request.categoryId,
      isCustomCategory: request.isCustomCategory,
      description: request.description,
      mediaPaths: request.mediaPaths,
      pickup: about(request.pickup),
      destination: request.destination && about(request.destination),
      urgency: request.urgency,
      status: 'published',
      createdAt: request.createdAt,
      scheduledAt: request.scheduledAt,
      currency: this.db.countryPacks[this.db.users[request.customerId]?.countryCode ?? '']?.currencyCode,
      preferredPrice: request.preferredPrice,
      itemFloat: request.itemFloat,
    };
  }

  /** The real feed is country-scoped server-side; never the caller's own requests, nor one of
   * somebody who blocked them or whom they blocked. */
  private inFeed(request: JobRequest): boolean {
    const me = this.currentUser;
    return (
      OPEN_FOR_OFFERS.has(request.status) &&
      request.customerId !== me.id &&
      !this.isBlockedPair(request.customerId, me.id) &&
      this.db.users[request.customerId]?.countryCode === me.countryCode
    );
  }

  async getHomeSummary(): Promise<ProviderHomeSummary> {
    await this.gate();
    const me = this.currentUser;
    const profile = this.db.providers[me.id];
    return {
      online: profile?.online ?? false,
      verificationStatus: me.providerVerification,
      todayEarnings: { amountMinor: 1260000, currency: 'NGN' },
      completedToday: 3,
      nearbyOpenRequests: Object.values(this.db.requests).filter((r) => this.inFeed(r)).length,
      documentWarnings: [{ documentTypeKey: 'docPoliceClearance', daysRemaining: 14 }],
    };
  }

  watchNearbyRequests(onChange: (requests: JobRequest[]) => void): Unsubscribe {
    const emit = () =>
      onChange(
        Object.values(this.db.requests)
          .filter((r) => this.inFeed(r))
          .sort((a, b) => b.createdAt.getTime() - a.createdAt.getTime())
          .map((r) => this.asFeedRow(r)),
      );
    emit();
    return this.db.jobEvents.subscribe(emit);
  }

  async getMyOffers(): Promise<Offer[]> {
    await this.gate();
    const me = this.currentUser.id;
    return Object.values(this.db.offers)
      .flat()
      .filter((o) => o.providerId === me)
      .sort((a, b) => b.createdAt.getTime() - a.createdAt.getTime());
  }

  async getMyOfferRequests(): Promise<OfferRequest[]> {
    const offers = await this.getMyOffers();
    const me = this.currentUser.id;
    return [...new Set(offers.map((o) => o.requestId))].flatMap((id) => {
      const request = this.db.requests[id];
      if (!request || this.isBlockedPair(request.customerId, me)) return [];
      const row = {
        threadId: `${id}:${me}`,
        requestId: id,
        categoryId: request.categoryId,
        isCustomCategory: request.isCustomCategory,
        urgency: request.urgency,
      };
      // Once the customer has chosen somebody else: the service, and closed.
      if (!OPEN_FOR_OFFERS.has(request.status) && !doesJob(request, me)) {
        return { ...row, status: 'closed' as const, hasDestination: false };
      }
      return {
        ...row,
        description: request.description,
        status: request.status,
        hasDestination: request.destination !== undefined,
        area: this.asFeedRow(request).pickup.point,
        scheduledAt: request.scheduledAt,
        itemFloat: request.itemFloat,
      };
    });
  }

  private myJobs(): JobRequest[] {
    const me = this.currentUser.id;
    return Object.values(this.db.requests)
      .filter((r) => doesJob(r, me))
      .sort((a, b) => b.createdAt.getTime() - a.createdAt.getTime());
  }

  watchMyJobs(onChange: (jobs: JobRequest[], unpaid: UnpaidJob[]) => void): Unsubscribe {
    const emit = () => {
      const jobs = this.myJobs();
      onChange(
        jobs.filter((r) => isPaidFor(r) && !isTerminalJobStatus(r.status)),
        jobs.flatMap((r) => (r.agreedPrice && !isPaidFor(r) ? { requestId: r.id, agreedPrice: r.agreedPrice } : [])),
      );
    };
    emit();
    return this.db.jobEvents.subscribe(emit);
  }

  async getMyJobsHistory(): Promise<JobRequest[]> {
    await this.gate();
    return this.myJobs().filter((r) => isPaidFor(r) && isTerminalJobStatus(r.status));
  }

  /**
   * `get_job_earnings`: the provider's side of each job's money (the price,
   * the commission and the net), for the jobs the caller is the provider or
   * the worker of.
   * Commission and net stay undefined until the payment starts, as on the
   * server. The customer's service charge is never part of it.
   */
  async getJobEarnings(jobIds: string[]): Promise<JobEarnings[]> {
    await this.gate();
    if (jobIds.length > 200) throw new AppError(ErrorCodes.invalidArgument);
    const me = this.currentUser.id;
    const rows: JobEarnings[] = [];
    for (const id of new Set(jobIds)) {
      const job = this.db.requests[id];
      if (!job?.agreedPrice || !doesJob(job, me)) continue;
      rows.push(this.db.jobEarnings[id] ?? { jobId: id, price: job.agreedPrice, tip: job.tip });
    }
    return rows;
  }

  async submitOffer(options: {
    requestId: string;
    amount: Money;
    idempotencyKey: string;
    message?: string;
  }): Promise<Offer> {
    await this.gate();
    const { requestId, amount, idempotencyKey, message } = options;
    return this.idempotent(
      `submitOffer:${requestId}`,
      idempotencyKey,
      `${amount.amountMinor} ${amount.currency}|${message ?? ''}`,
      () => {
        const me = this.currentUser;
        if (me.providerVerification !== 'verified') {
          throw new AppError(ErrorCodes.providerNotVerified);
        }
        const request = this.db.requests[requestId];
        if (!request || !OPEN_FOR_OFFERS.has(request.status)) {
          throw new AppError(ErrorCodes.requestNotFound);
        }
        if (request.customerId === me.id) throw new AppError(ErrorCodes.selfDealingBlocked);
        if (this.isBlockedPair(request.customerId, me.id)) throw new AppError(ErrorCodes.blocked);
        // A business provider bids only once its business is verified.
        const ownBusiness = Object.entries(businessRecords).find(
          ([orgId, record]) => record.isProvider && this.db.organizations[orgId]?.ownerId === me.id,
        );
        if (ownBusiness && this.db.organizations[ownBusiness[0]]?.verificationStatus !== 'verified') {
          throw new AppError(ErrorCodes.organizationNotVerified);
        }
        if (!Number.isSafeInteger(amount.amountMinor) || amount.amountMinor <= 0) {
          throw new AppError(ErrorCodes.priceOutOfRange);
        }
        const list = (this.db.offers[requestId] ??= []);
        if (list.some((o) => o.providerId === me.id && (o.status === 'pending' || o.status === 'countered'))) {
          throw new AppError(ErrorCodes.offerAlreadyPending);
        }
        const profile = this.db.providers[me.id];
        const offer: Offer = {
          id: mockId('offer'),
          requestId,
          providerId: me.id,
          providerName: me.displayName,
          providerRating: profile?.rating ?? 0,
          providerTrustLevel: me.trustLevel,
          amount,
          status: 'pending',
          round: 1,
          createdAt: this.now(),
          message,
          expiresAt: new Date(this.now().getTime() + 10 * 60_000),
        };
        list.push(offer);
        if (request.status === 'published') {
          const updated: JobRequest = { ...request, status: 'offers_received' };
          this.db.requests[requestId] = updated;
          this.db.jobEvents.emit(updated);
        }
        this.db.offerEvents.emit(offer);
        return offer;
      },
    );
  }

  /** The heartbeat between jobs; the mock keeps nothing. */
  async reportPosition(_point: GeoPoint, _accuracyMetres?: number): Promise<void> {}

  /** set_online takes no idempotency key server-side: the toggle replays as itself. */
  async setOnline(online: boolean, _idempotencyKey: string): Promise<boolean> {
    await this.gate();
    const me = this.currentUser;
    if (online && me.providerVerification === 'expired') throw new AppError(ErrorCodes.kycExpired);
    if (online && me.providerVerification !== 'verified') {
      throw new AppError(ErrorCodes.providerNotVerified);
    }
    const profile = this.db.providers[me.id];
    if (profile) this.db.providers[me.id] = { ...profile, online };
    return online;
  }
}

/** `set_job_status`: within 150 metres of the pickup, as the crow flies. */
function atPickup(job: JobRequest, position: GeoPoint | undefined): boolean {
  const pickup = job.pickup?.point;
  if (!pickup || !position) return false;
  const metresPerDegree = 111_320;
  const north = (position.latitude - pickup.latitude) * metresPerDegree;
  const east =
    (position.longitude - pickup.longitude) * metresPerDegree * Math.cos((pickup.latitude * Math.PI) / 180);
  return Math.hypot(north, east) <= 150;
}

/**
 * The provider's side of job execution: the state machine runs here the way
 * `set_job_status`, `verify_pin` and `submit_proof` run it server-side.
 */
export class MockProviderJobRepository extends MockRepo {
  constructor(db: MockDatabase, behavior: MockBehavior) {
    super(db, behavior);
  }

  private deliveryPinVerified: Record<string, boolean> = {};

  private myJob(jobId: string): JobRequest {
    const job = this.db.requests[jobId];
    if (!job) throw new AppError(ErrorCodes.requestNotFound);
    if (!doesJob(job, this.currentUser.id)) throw new AppError(ErrorCodes.permissionDenied);
    return job;
  }

  private save(job: JobRequest): JobRequest {
    this.db.requests[job.id] = job;
    this.db.jobEvents.emit(job);
    return job;
  }

  async requestStatusChange(
    jobId: string,
    target: JobStatus,
    options: { idempotencyKey: string; location?: GeoPoint; reasonCode?: string },
  ): Promise<JobRequest> {
    await this.gate();
    return this.idempotent(
      `setJobStatus:${jobId}`,
      options.idempotencyKey,
      `${target}|${options.reasonCode ?? ''}`,
      () => {
        const job = this.myJob(jobId);
        const allowed: Partial<Record<JobStatus, JobStatus>> = {
          paid_held: 'en_route',
          assigned: 'en_route',
          en_route: 'arrived',
          in_progress: 'completed_by_provider',
        };
        if (allowed[job.status] !== target) throw new AppError(ErrorCodes.illegalTransition);
        if (target === 'arrived' && !options.reasonCode && !atPickup(job, options.location)) {
          throw new AppError(ErrorCodes.notAtPickup);
        }
        if (target === 'completed_by_provider') {
          const category = this.db.categories.find((c) => c.id === job.categoryId);
          const proofs = this.db.proofs[jobId] ?? [];
          const missing = Object.entries(category?.proofRequirements ?? {}).some(
            ([kind, count]) => proofs.filter((p) => p.kind === kind).length < count,
          );
          if (missing) throw new AppError(ErrorCodes.proofRequired);
          if (job.destination && !this.deliveryPinVerified[jobId]) {
            throw new AppError(ErrorCodes.proofRequired);
          }
          // requests_require_float_receipt: what the goods cost is said before the job is done.
          const topUp = job.floatTopUp?.status;
          if (
            (job.itemFloat?.amountMinor ?? 0) > 0 &&
            !job.floatReceipt &&
            topUp !== 'requested' &&
            topUp !== 'approved' &&
            topUp !== 'paid'
          ) {
            throw new AppError(ErrorCodes.proofRequired, { details: 'float_receipt' });
          }
        }
        return this.save({ ...job, status: target });
      },
    );
  }

  /** A wrong PIN returns a result; only the exhausted case raises. */
  async verifyHandoverPin(
    jobId: string,
    pin: string,
    kind: HandoverPinKind,
    idempotencyKey: string,
  ): Promise<PinVerificationResult> {
    await this.gate();
    return this.idempotent(`verifyPin:${jobId}:${kind}`, idempotencyKey, pin, () => {
      const job = this.myJob(jobId);
      if (kind === 'pickup' && job.status !== 'arrived') throw new AppError(ErrorCodes.illegalTransition);
      if (kind === 'delivery' && job.status !== 'in_progress') {
        throw new AppError(ErrorCodes.illegalTransition);
      }
      const held = this.handoverPin(jobId, kind);
      if (held.wrongTries >= 5) throw new AppError(ErrorCodes.pinAttemptsExceeded);
      if (pin !== held.pin) {
        held.wrongTries += 1;
        return { verified: false, status: job.status, attemptsRemaining: 5 - held.wrongTries };
      }
      held.wrongTries = 0;
      if (kind === 'pickup') {
        const updated = this.save({ ...job, status: 'in_progress' });
        return { verified: true, status: updated.status, attemptsRemaining: 5 };
      }
      this.deliveryPinVerified[jobId] = true;
      return { verified: true, status: job.status, attemptsRemaining: 5 };
    });
  }

  async submitProof(options: {
    jobId: string;
    kind: ProofKind;
    storagePath: string;
    idempotencyKey: string;
    capturedAt?: Date;
  }): Promise<Proof> {
    await this.gate();
    const { jobId, kind, storagePath, idempotencyKey, capturedAt } = options;
    return this.idempotent(`submitProof:${jobId}`, idempotencyKey, `${kind}|${storagePath}`, () => {
      const job = this.myJob(jobId);
      if (job.status !== 'in_progress' && job.status !== 'completed_by_provider') {
        throw new AppError(ErrorCodes.illegalTransition);
      }
      if (!storagePath.startsWith(`${jobId}/`)) throw new AppError(ErrorCodes.permissionDenied);
      const proof: Proof = {
        id: mockId('proof'),
        jobId,
        providerId: this.currentUser.id,
        kind,
        storagePath,
        createdAt: this.now(),
        capturedAt,
      };
      (this.db.proofs[jobId] ??= []).push(proof);
      return proof;
    });
  }

  async getProofs(jobId: string): Promise<Proof[]> {
    await this.gate();
    const job = this.db.requests[jobId];
    const me = this.currentUser.id;
    if (!job || (!doesJob(job, me) && job.customerId !== me)) {
      throw new AppError(ErrorCodes.requestNotFound);
    }
    return [...(this.db.proofs[jobId] ?? [])];
  }

  /** The provider's live position for the customer's map: dropped by the mock. */
  async publishProviderLocation(_jobId: string, _point: GeoPoint): Promise<void> {}
}

/** Uploads land nowhere in the mock; the path is built the way the bucket policies read it. */
export class MockMediaUploadRepository extends MockRepo {
  constructor(db: MockDatabase, behavior: MockBehavior) {
    super(db, behavior);
  }

  async upload(options: { bucket: UploadBucket; file: Blob; requestId?: string }): Promise<string> {
    await this.gate();
    if (options.file.size === 0) throw new AppError(ErrorCodes.invalidArgument);
    const jobScoped = options.bucket === 'job-proofs' || options.bucket === 'receipts';
    if (jobScoped && !options.requestId) throw new AppError(ErrorCodes.invalidArgument);
    const folder = jobScoped ? options.requestId! : this.currentUser.id;
    return `${folder}/${mockId('file')}`;
  }
}

const REQUIRED_STEPS: readonly KycStepKind[] = [
  'government_id',
  'provider_facial',
  'id_document_capture',
  'police_clearance',
  'address',
  'guarantor',
  'payout_account',
];

const MOTORIZED = new Set(['motorcycle', 'tricycle', 'car', 'van', 'truck']);

export class MockProviderKycRepository extends MockRepo {
  constructor(db: MockDatabase, behavior: MockBehavior) {
    super(db, behavior);
  }

  private profile(): ProviderKycProfile {
    const me = this.currentUser.id;
    const existing = this.db.kycProfiles[me];
    if (existing) return existing;
    const created: ProviderKycProfile = {
      userId: me,
      kind: 'individual',
      serviceCategoryIds: [],
      serviceAreaIds: [],
      overallStatus: 'not_started',
      steps: [...REQUIRED_STEPS, 'vehicle_documents', 'credentials'].map((kind) => ({
        kind: kind as KycStepKind,
        status: 'not_started',
        attemptCount: 0,
      })),
    };
    this.db.kycProfiles[me] = created;
    return created;
  }

  async getKycProfile(): Promise<ProviderKycProfile> {
    await this.gate();
    return this.profile();
  }

  async saveOnboarding(input: ProviderOnboardingInput, idempotencyKey: string): Promise<ProviderKycProfile> {
    await this.gate();
    return this.idempotent('saveOnboarding', idempotencyKey, JSON.stringify(input), () => {
      if (input.serviceCategoryIds.length === 0) throw new AppError(ErrorCodes.invalidArgument);
      const codes = new Set(
        (this.db.countryPacks[this.currentUser.countryCode]?.serviceAreas ?? []).map((a) => a.code),
      );
      if (input.serviceAreaIds.some((code) => !codes.has(code))) {
        throw new AppError(ErrorCodes.cityNotFound);
      }
      const known = new Set(this.db.categories.map((c) => c.id));
      if (input.serviceCategoryIds.some((id) => !known.has(id))) throw new AppError(ErrorCodes.categoryNotFound);
      const saved = this.profile();
      const updated: ProviderKycProfile = {
        ...saved,
        serviceCategoryIds: [...input.serviceCategoryIds],
        serviceAreaIds: [...input.serviceAreaIds],
      };
      this.db.kycProfiles[updated.userId] = updated;
      const me = this.currentUser;
      if (me.providerVerification === 'unverified') {
        this.db.users[me.id] = { ...me, providerStatus: 'pending_verification' };
      }
      // As the server: the services and areas are written by then, no vehicle leaves the old one,
      // and an approved provider's is not theirs to change.
      if (input.vehicleType === undefined || input.vehicleType === saved.vehicleType) return updated;
      if (saved.overallStatus === 'verified') throw new AppError(ErrorCodes.invalidArgument);
      return (this.db.kycProfiles[updated.userId] = { ...updated, vehicleType: input.vehicleType });
    });
  }

  async submitStep(input: KycStepInput, idempotencyKey: string): Promise<ProviderKycProfile> {
    await this.gate();
    return this.idempotent(`submitKycStep:${input.kind}`, idempotencyKey, JSON.stringify(input), () => {
      if (input.kind === 'provider_facial' && this.behavior.failLiveness) {
        throw new AppError(ErrorCodes.verificationFailed);
      }
      const profile = this.profile();
      const steps = profile.steps.map((s) =>
        s.kind === input.kind
          ? { ...s, status: 'in_review' as const, attemptCount: s.attemptCount + 1, submittedAt: this.now() }
          : s,
      );
      const updated: ProviderKycProfile = {
        ...profile,
        steps,
        overallStatus: profile.overallStatus === 'not_started' ? 'in_progress' : profile.overallStatus,
      };
      this.db.kycProfiles[updated.userId] = updated;
      return updated;
    });
  }

  /** The name lookup is the gateway's, server-side; the mock answers with the verified name. */
  async resolvePayoutAccount(input: { bankCode: string; accountNumber: string }): Promise<PayoutAccountResult> {
    await this.gate();
    if (!/^\d{10}$/.test(input.accountNumber)) throw new AppError(ErrorCodes.invalidArgument);
    return {
      bankCode: input.bankCode,
      maskedAccountNumber: `••••••${input.accountNumber.slice(-4)}`,
      resolvedName: this.currentUser.displayName.toUpperCase(),
      nameMatch: true,
    };
  }

  async submitForReview(idempotencyKey: string): Promise<ProviderKycProfile> {
    await this.gate();
    return this.idempotent('submitKycForReview', idempotencyKey, '', () => {
      const profile = this.profile();
      const required = [...REQUIRED_STEPS];
      if (profile.vehicleType && MOTORIZED.has(profile.vehicleType)) required.push('vehicle_documents');
      const done = (kind: KycStepKind) =>
        profile.steps.some((s) => s.kind === kind && (s.status === 'in_review' || s.status === 'verified'));
      if (!required.every(done)) throw new AppError(ErrorCodes.kycIncomplete);
      const updated: ProviderKycProfile = {
        ...profile,
        overallStatus: profile.overallStatus === 'verified' ? 'verified' : 'in_review',
        submittedForReviewAt: this.now(),
      };
      this.db.kycProfiles[updated.userId] = updated;
      return updated;
    });
  }
}

export class MockProviderToolsRepository extends MockRepo {
  constructor(db: MockDatabase, behavior: MockBehavior) {
    super(db, behavior);
  }

  async getEarningsGoal(): Promise<EarningsGoal | undefined> {
    await this.gate();
    return this.db.earningsGoals[this.currentUser.id];
  }

  async setEarningsGoal(target: Money, period: GoalPeriod, idempotencyKey: string): Promise<EarningsGoal> {
    await this.gate();
    return this.idempotent('setEarningsGoal', idempotencyKey, `${target.amountMinor}|${period}`, () => {
      if (!Number.isSafeInteger(target.amountMinor) || target.amountMinor <= 0) {
        throw new AppError(ErrorCodes.invalidArgument);
      }
      const previous = this.db.earningsGoals[this.currentUser.id];
      const goal: EarningsGoal = {
        target,
        period,
        progress: previous?.progress ?? { amountMinor: 0, currency: target.currency },
      };
      this.db.earningsGoals[this.currentUser.id] = goal;
      return goal;
    });
  }

  /** Coarse cells with open requests, never a pickup (the k-anonymity floor applies server-side). */
  async getDemandHeatmap(): Promise<DemandZone[]> {
    await this.gate();
    return [
      { id: 'cell-lekki', label: 'Lekki Phase 1', center: { latitude: 6.448, longitude: 3.472 }, intensity: 0.9, openRequests: 14 },
      { id: 'cell-yaba', label: 'Yaba', center: { latitude: 6.509, longitude: 3.371 }, intensity: 0.6, openRequests: 9 },
      { id: 'cell-ikeja', label: 'Ikeja', center: { latitude: 6.6, longitude: 3.35 }, intensity: 0.4, openRequests: 6 },
    ];
  }

  async getInsights(): Promise<ProviderInsights> {
    await this.gate();
    return {
      acceptanceRate: 0.82,
      completionRate: 0.97,
      avgRating: 4.8,
      ratingCount: 41,
      fiveStarShare: 0.86,
      avgResponseTimeSeconds: 80,
      periodDays: 30,
    };
  }
}

export class MockOrganizationRepository extends MockRepo {
  constructor(db: MockDatabase, behavior: MockBehavior) {
    super(db, behavior);
  }

  private myOrgId(): string | undefined {
    const me = this.currentUser.id;
    return Object.keys(this.db.orgMembers).find((id) =>
      this.db.orgMembers[id].some((m) => m.userId === me),
    );
  }

  private requireOrg(): Organization {
    const id = this.myOrgId();
    const org = id ? this.db.organizations[id] : undefined;
    if (!org) throw new AppError(ErrorCodes.permissionDenied);
    return { ...org, myRole: this.myRole(org.id) ?? 'worker' };
  }

  private myRole(orgId: string): BusinessRole | undefined {
    return this.db.orgMembers[orgId]?.find((m) => m.userId === this.currentUser.id)?.role;
  }

  private requireManager(orgId: string): void {
    const role = this.myRole(orgId);
    if (role !== 'owner' && role !== 'dispatcher') throw new AppError(ErrorCodes.orgRoleRequired);
  }

  async getMyOrganization(): Promise<Organization | undefined> {
    await this.gate();
    return this.myOrgId() ? this.requireOrg() : undefined;
  }

  async getMembers(): Promise<OrgMember[]> {
    await this.gate();
    const org = this.requireOrg();
    const owner = this.myRole(org.id) === 'owner';
    return (this.db.orgMembers[org.id] ?? []).map((m) =>
      owner ? m : { ...m, earningsToDate: undefined },
    );
  }

  async registerOrganization(options: {
    legalName: string;
    registrationNumber: string;
    idempotencyKey: string;
  }): Promise<Organization> {
    await this.gate();
    const { legalName, registrationNumber, idempotencyKey } = options;
    return this.idempotent('registerOrganization', idempotencyKey, `${legalName}|${registrationNumber}`, () => {
      if (this.myOrgId()) throw new AppError(ErrorCodes.invalidState);
      if (legalName.trim().length < 2 || registrationNumber.trim().length < 4) {
        throw new AppError(ErrorCodes.invalidArgument);
      }
      const me = this.currentUser;
      const org: Organization = {
        id: mockId('org'),
        name: legalName.trim(),
        ownerId: me.id,
        verificationStatus: 'pending',
        payoutAccountSet: false,
        memberCount: 1,
        activeVehicleCount: 0,
        myRole: 'owner',
      };
      this.db.organizations[org.id] = org;
      this.db.orgMembers[org.id] = [
        {
          userId: me.id,
          displayName: me.displayName,
          role: 'owner',
          verificationStatus: me.providerVerification,
          jobsCompleted: this.db.providers[me.id]?.completedJobs ?? 0,
          earningsToDate: { amountMinor: 0, currency: 'NGN' },
        },
      ];
      this.db.vehicles[org.id] = [];
      return org;
    });
  }

  async getMyBusinessAccounts(): Promise<BusinessAccount[]> {
    await this.gate();
    const me = this.currentUser.id;
    return Object.entries(this.db.orgMembers).flatMap(([orgId, members]) => {
      const role = members.find((m) => m.userId === me)?.role;
      const org = this.db.organizations[orgId];
      if (!org || (role !== 'owner' && role !== 'dispatcher')) return [];
      const record = businessRecords[orgId];
      const account: BusinessAccount = {
        organizationId: orgId,
        legalName: org.name,
        role,
        verificationStatus: org.verificationStatus,
        businessType: record?.details.businessType,
        isCustomer: record?.isCustomer ?? false,
        isProvider: record?.isProvider ?? true,
        suspended: false,
        registrationMasked: maskTail(record?.registrationNumber),
        taxIdMasked: maskTail(record?.taxId),
        industry: record?.details.industry,
        addressLine: record?.details.addressLine,
        city: record?.details.city,
        stateRegion: record?.details.stateRegion,
        contactEmail: record?.details.contactEmail,
        contactPhone: record?.details.contactPhone,
      };
      return [account];
    });
  }

  async registerBusiness(input: RegisterBusinessInput, idempotencyKey: string): Promise<string> {
    await this.gate();
    return this.idempotent('registerBusiness', idempotencyKey, JSON.stringify(input), () => {
      const legalName = input.legalName.trim();
      const number = input.registrationNumber.replace(/[\s./-]/g, '');
      const tooLong = (v: string | undefined, max: number) => (v?.trim().length ?? 0) > max;
      if (
        legalName.length < 2 ||
        legalName.length > 160 ||
        number.length < 3 ||
        number.length > 40 ||
        (input.contactEmail?.trim() && !EMAIL.test(input.contactEmail.trim())) ||
        (input.contactPhone?.trim() && !PHONE.test(input.contactPhone.replace(/[\s-]/g, ''))) ||
        tooLong(input.addressLine, 200) ||
        tooLong(input.city, 80) ||
        tooLong(input.stateRegion, 80)
      ) {
        throw new AppError(ErrorCodes.invalidArgument);
      }
      const me = this.currentUser;
      const mine = this.myOrgId();
      const sameNumber = Object.keys(businessRecords).find((id) => businessRecords[id].registrationNumber === number);
      if (sameNumber && sameNumber !== mine) throw new AppError(ErrorCodes.organizationAlreadyRegistered);
      if (mine && sameNumber !== mine) throw new AppError(ErrorCodes.alreadyInOrganization);
      const details = {
        businessType: input.businessType,
        industry: input.industry?.trim() || undefined,
        addressLine: input.addressLine?.trim() || undefined,
        city: input.city?.trim() || undefined,
        stateRegion: input.stateRegion?.trim() || undefined,
        contactEmail: input.contactEmail?.trim() || undefined,
        contactPhone: input.contactPhone?.trim() || undefined,
      };
      if (mine) {
        // The same business again: add the other purpose and fill the details.
        const record = businessRecords[mine];
        record.isCustomer ||= input.purpose === 'customer';
        record.isProvider ||= input.purpose === 'provider';
        record.details = { ...record.details, ...details };
        record.taxId = input.taxId?.trim() || record.taxId;
        return mine;
      }
      const org: Organization = {
        id: mockId('org'),
        name: legalName,
        ownerId: me.id,
        verificationStatus: 'pending',
        payoutAccountSet: false,
        memberCount: 1,
        activeVehicleCount: 0,
        myRole: 'owner',
      };
      this.db.organizations[org.id] = org;
      this.db.orgMembers[org.id] = [
        {
          userId: me.id,
          displayName: me.displayName,
          role: 'owner',
          verificationStatus: me.providerVerification,
          jobsCompleted: this.db.providers[me.id]?.completedJobs ?? 0,
        },
      ];
      this.db.vehicles[org.id] = [];
      businessRecords[org.id] = {
        registrationNumber: number,
        taxId: input.taxId?.trim() || undefined,
        isCustomer: input.purpose === 'customer',
        isProvider: input.purpose === 'provider',
        details,
      };
      return org.id;
    });
  }

  async getMyInvitations(): Promise<OrgInvitation[]> {
    await this.gate();
    return [...(this.db.orgInvitations[this.currentUser.id] ?? [])];
  }

  async acceptInvitation(organizationId: string, idempotencyKey: string): Promise<Organization> {
    await this.gate();
    return this.idempotent(`acceptInvite:${organizationId}`, idempotencyKey, '', () => {
      const me = this.currentUser;
      const invitations = this.db.orgInvitations[me.id] ?? [];
      const invitation = invitations.find((i) => i.organizationId === organizationId);
      const org = this.db.organizations[organizationId];
      if (!invitation || !org) throw new AppError(ErrorCodes.invalidState);
      if (this.myOrgId()) throw new AppError(ErrorCodes.invalidState);
      this.db.orgInvitations[me.id] = invitations.filter((i) => i.organizationId !== organizationId);
      const members = (this.db.orgMembers[organizationId] ?? []).filter((m) => m.userId !== `invite-${me.email}`);
      members.push({
        userId: me.id,
        displayName: me.displayName,
        role: invitation.role,
        verificationStatus: me.providerVerification,
        jobsCompleted: this.db.providers[me.id]?.completedJobs ?? 0,
      });
      this.db.orgMembers[organizationId] = members;
      this.db.organizations[organizationId] = { ...org, memberCount: members.length };
      return this.requireOrg();
    });
  }

  async inviteMember(options: { email: string; role: BusinessRole; idempotencyKey: string }): Promise<void> {
    await this.gate();
    const { role, idempotencyKey } = options;
    const email = options.email.trim().toLowerCase();
    return this.idempotent(`invite:${email}`, idempotencyKey, role, () => {
      const org = this.requireOrg();
      if (org.myRole !== 'owner') throw new AppError(ErrorCodes.orgRoleRequired);
      if (!EMAIL.test(email) || email === this.currentUser.email) throw new AppError(ErrorCodes.invalidArgument);
      // Listed the same whether or not the address has an account.
      const id = `invite-${email}`;
      const others = this.db.orgMembers[org.id].filter((m) => m.userId !== id);
      this.db.orgMembers[org.id] = [
        ...others,
        {
          userId: id,
          displayName: `${email[0]}***@${email.split('@')[1][0]}***.${email.split('.').pop()}`,
          invited: true,
          role,
          verificationStatus: 'pending',
          jobsCompleted: 0,
        },
      ];
      this.db.organizations[org.id] = { ...this.db.organizations[org.id], memberCount: others.length + 1 };
      const user = Object.values(this.db.users).find((u) => u.email === email);
      if (user) {
        (this.db.orgInvitations[user.id] ??= []).push({
          organizationId: org.id,
          organizationName: org.name,
          role,
          invitedAt: this.now(),
        });
      }
    });
  }

  async removeMember(userId: string, idempotencyKey: string): Promise<void> {
    await this.gate();
    return this.idempotent(`removeMember:${userId}`, idempotencyKey, '', () => {
      const org = this.requireOrg();
      if (this.myRole(org.id) !== 'owner') throw new AppError(ErrorCodes.orgRoleRequired);
      if (userId === org.ownerId) throw new AppError(ErrorCodes.invalidState);
      this.db.orgMembers[org.id] = (this.db.orgMembers[org.id] ?? []).filter((m) => m.userId !== userId);
      this.db.organizations[org.id] = { ...org, memberCount: Math.max(1, org.memberCount - 1) };
    });
  }

  async getAssignableJobs(): Promise<JobRequest[]> {
    await this.gate();
    const org = this.requireOrg();
    this.requireManager(org.id);
    return (this.db.orgAssignableJobs[org.id] ?? [])
      .map((id) => this.db.requests[id])
      .filter((job): job is JobRequest => job !== undefined);
  }

  async assignJob(options: { jobId: string; workerId: string; idempotencyKey: string }): Promise<JobRequest> {
    await this.gate();
    const { jobId, workerId, idempotencyKey } = options;
    return this.idempotent(`dispatch:${jobId}`, idempotencyKey, workerId, () => {
      const org = this.requireOrg();
      this.requireManager(org.id);
      const pending = this.db.orgAssignableJobs[org.id] ?? [];
      const job = this.db.requests[jobId];
      if (!job || !pending.includes(jobId)) throw new AppError(ErrorCodes.invalidState);
      const worker = this.db.orgMembers[org.id]?.find((m) => m.userId === workerId);
      if (!worker || worker.verificationStatus !== 'verified') {
        throw new AppError(ErrorCodes.workerNotEligible);
      }
      this.db.orgAssignableJobs[org.id] = pending.filter((id) => id !== jobId);
      const updated: JobRequest = { ...job, workerId, status: 'assigned' };
      this.db.requests[jobId] = updated;
      this.db.jobEvents.emit(updated);
      return updated;
    });
  }

  async getVehicles(): Promise<Vehicle[]> {
    await this.gate();
    const org = this.requireOrg();
    return [...(this.db.vehicles[org.id] ?? [])];
  }

  async upsertVehicle(vehicle: Omit<Vehicle, 'id' | 'organizationId'> & { id?: string }, idempotencyKey: string): Promise<Vehicle> {
    await this.gate();
    return this.idempotent('registerVehicle', idempotencyKey, JSON.stringify(vehicle), () => {
      const org = this.requireOrg();
      this.requireManager(org.id);
      if (vehicle.plate.trim().length < 4) throw new AppError(ErrorCodes.invalidArgument);
      const list = (this.db.vehicles[org.id] ??= []);
      if (vehicle.id && list.some((v) => v.id === vehicle.id)) {
        // A plate is sealed and documents are reviewed: a change is a new registration.
        throw new AppError(ErrorCodes.featureUnavailable);
      }
      const plate = vehicle.plate.trim().toUpperCase();
      const created: Vehicle = {
        id: mockId('veh'),
        organizationId: org.id,
        type: vehicle.type,
        plate: `${plate.slice(0, 3)} •••• ${plate.slice(-3)}`,
        assignedWorkerId: vehicle.assignedWorkerId,
        documentExpiry: vehicle.documentExpiry,
      };
      list.push(created);
      this.db.organizations[org.id] = { ...org, activeVehicleCount: list.length };
      return created;
    });
  }

  async assignVehicle(vehicleId: string, workerId: string | undefined, idempotencyKey: string): Promise<Vehicle> {
    await this.gate();
    return this.idempotent(`assignVehicle:${vehicleId}`, idempotencyKey, workerId ?? '', () => {
      const org = this.requireOrg();
      this.requireManager(org.id);
      const list = this.db.vehicles[org.id] ?? [];
      const index = list.findIndex((v) => v.id === vehicleId);
      if (index < 0) throw new AppError(ErrorCodes.invalidState);
      const updated = { ...list[index], assignedWorkerId: workerId };
      list[index] = updated;
      return updated;
    });
  }
}
