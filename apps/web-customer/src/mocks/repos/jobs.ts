// Payment, tracking, chat, rating and safety repositories (customer scope).
// The client never marks anything paid/delivered itself — status flips
// arrive as events from the simulated gateway webhook / server verify.

import { AppError, ErrorCodes } from '../errors';
import type { MockDatabase } from '../fixtures';
import { simulateCustomerCharge, simulateJobEarnings, type MockBehavior } from '../behavior';
import type {
  ChatMessage,
  ChatMessageType,
  ErrandReportReason,
  FloatTopUp,
  GeoPoint,
  LivePosition,
  HandoverPinKind,
  JobRequest,
  JobStatus,
  Money,
  Payment,
  PaymentMethod,
  PaymentQuote,
  PaymentSession,
  PaymentVerification,
  Rating,
  SharedTrip,
  SosAlert,
  TripShare,
  UserReport,
} from '../types';
import { doesJob } from '../../lib/jobPeople';
import { TRIP_SHARE_STATUSES } from '../../lib/sharedTrip';
import { MockRepo, type Unsubscribe } from './base';

const PAYMENT_TTL_MS = 15 * 60_000;

export class MockPaymentRepository extends MockRepo {
  constructor(db: MockDatabase, behavior: MockBehavior) {
    super(db, behavior);
  }

  private readonly timers = new Set<ReturnType<typeof setTimeout>>();

  async getPaymentForJob(jobId: string): Promise<Payment | undefined> {
    await this.gate();
    const id = this.db.paymentByJob[jobId];
    return id ? this.db.payments[id] : undefined;
  }

  /** Emits the current payment (or undefined) immediately, then changes. */
  watchPaymentForJob(
    jobId: string,
    onChange: (payment: Payment | undefined) => void,
  ): Unsubscribe {
    const id = this.db.paymentByJob[jobId];
    onChange(id ? this.db.payments[id] : undefined);
    return this.db.paymentEvents.subscribe((p) => {
      if (p.jobId === jobId) onChange(p);
    });
  }

  private setJob(jobId: string, patch: Partial<JobRequest>): void {
    const job = this.db.requests[jobId];
    if (!job) return;
    const updated: JobRequest = { ...job, ...patch };
    this.db.requests[jobId] = updated;
    this.db.jobEvents.emit(updated);
  }

  private setPayment(payment: Payment): void {
    this.db.payments[payment.id] = payment;
    this.db.paymentEvents.emit(payment);
  }

  /**
   * Throws ERR_INVALID_STATE unless the job is AGREED (first attempt) or
   * PAYMENT_PENDING (retry within the TTL). The simulated webhook flips the
   * payment to HELD (or FAILED with failure injection) after
   * `paymentConfirmDelayMs`; a pending payment past its TTL fails with
   * `paymentTtlExpired`.
   */
  /** Percent off the agreed price, capped; unknown or expired codes fail the same way. */
  private promoDiscount(code: string, agreed: Money): Money {
    const promo = this.db.promos[code.trim().toUpperCase()];
    if (!promo || promo.expiresAt.getTime() < this.now().getTime()) {
      throw new AppError(ErrorCodes.promoInvalid);
    }
    let minor = Math.floor((agreed.amountMinor * promo.percentOff) / 100);
    const cap = promo.maxDiscount;
    if (cap && cap.currency === agreed.currency) minor = Math.min(minor, cap.amountMinor);
    return { amountMinor: minor, currency: agreed.currency };
  }

  async previewPromo(options: { jobId: string; code: string }): Promise<Money> {
    await this.gate();
    const agreed = this.db.requests[options.jobId]?.agreedPrice;
    if (!agreed) throw new AppError(ErrorCodes.invalidState);
    return this.promoDiscount(options.code, agreed);
  }

  /**
   * `get_payment_quote`: what starting a payment would charge right now,
   * line by line, from the same arithmetic `initializePayment` charges with.
   * Read-only. A promo code is checked exactly as paying checks it.
   */
  async getPaymentQuote(options: { jobId: string; promoCode?: string }): Promise<PaymentQuote> {
    await this.gate();
    const job = this.db.requests[options.jobId];
    if (!job || job.customerId !== this.currentUser.id) {
      throw new AppError(ErrorCodes.requestNotFound);
    }
    const price = job.agreedPrice;
    if (!price) throw new AppError(ErrorCodes.jobNotFound);
    if (job.status !== 'agreed' && job.status !== 'payment_pending') {
      throw new AppError(ErrorCodes.illegalTransition);
    }
    if (this.behavior.providerMayNotWork) throw new AppError(ErrorCodes.offerNotActive);
    const code = options.promoCode?.trim();
    const discount = code ? this.promoDiscount(code, price) : undefined;
    return simulateCustomerCharge(price, { discount, goodsMoney: job.itemFloat });
  }

  async initializePayment(options: {
    jobId: string;
    method: PaymentMethod;
    idempotencyKey: string;
    promoCode?: string;
  }): Promise<PaymentSession> {
    await this.gate();
    const { jobId, method, idempotencyKey, promoCode } = options;
    return this.idempotent(`initializePayment:${jobId}`, idempotencyKey, method, () => {
      const user = this.currentUser;
      const job = this.db.requests[jobId];
      if (!job) throw new AppError(ErrorCodes.unknown);
      if (job.customerId !== user.id) {
        throw new AppError(ErrorCodes.permissionDenied);
      }
      const agreed = job.agreedPrice;
      if (!agreed || (job.status !== 'agreed' && job.status !== 'payment_pending')) {
        throw new AppError(ErrorCodes.invalidState);
      }
      // The country names how its customers pay; a pack with no list yet
      // restricts nothing, as on the server.
      const listed = this.db.countryPacks[user.countryCode]?.paymentMethods ?? [];
      if (listed.length > 0 && !listed.includes(method)) {
        throw new AppError(ErrorCodes.invalidArgument);
      }
      const existingId = this.db.paymentByJob[jobId];
      const existing = existingId ? this.db.payments[existingId] : undefined;
      if (existing && existing.status === 'held') {
        throw new AppError(ErrorCodes.invalidState);
      }
      const sessionFor = (payment: Payment): PaymentSession => ({
        payment,
        ussdCode: method === 'ussd' ? '*737*000#...' : undefined,
        reference: method === 'bank_transfer' ? payment.gatewayReference : undefined,
      });
      // Retry within the TTL: return the in-flight payment (same as the
      // server returning the existing pending attempt).
      if (existing && existing.status === 'pending') {
        return sessionFor(existing);
      }
      const discount = promoCode?.trim() ? this.promoDiscount(promoCode, agreed) : undefined;
      // The provider's side is set once, when the first payment starts.
      this.db.jobEarnings[jobId] ??= simulateJobEarnings(jobId, agreed, { tip: job.tip });
      const charge = simulateCustomerCharge(agreed, { discount, goodsMoney: job.itemFloat });
      const id = `pay-${Date.now()}`;
      const payment: Payment = {
        id,
        jobId,
        amount: charge.total,
        method,
        status: 'pending',
        createdAt: this.now(),
        gatewayReference: `FLW-MOCK-${id}`,
        expiresAt: new Date(this.now().getTime() + PAYMENT_TTL_MS),
        charge,
      };
      this.db.payments[id] = payment;
      this.db.paymentByJob[jobId] = id;
      this.setJob(jobId, { status: 'payment_pending', expiresAt: payment.expiresAt });
      this.db.paymentEvents.emit(payment);

      // Simulated gateway webhook + server-side verify.
      const confirmTimer = setTimeout(() => {
        if (this.behavior.failNextPayment || this.behavior.providerMayNotWork) {
          this.behavior.failNextPayment = false;
          this.setPayment({
            ...this.db.payments[id],
            status: 'failed',
            failureReasonKey: this.behavior.providerMayNotWork
              ? 'provider_unavailable'
              : 'gateway_declined',
          });
          // Back to AGREED so the customer can re-attempt payment.
          this.setJob(jobId, { status: 'agreed' });
          return;
        }
        const current = this.db.payments[id];
        if (current.status !== 'pending') return;
        this.setPayment({ ...current, status: 'held', paidAt: this.now() });
        this.setJob(jobId, { status: 'paid_held' });
      }, this.behavior.paymentConfirmDelayMs);
      this.timers.add(confirmTimer);

      // Payment TTL worker: an unconfirmed payment expires and the job
      // returns to AGREED for a fresh attempt.
      if (payment.expiresAt) {
        const expiryTimer = setTimeout(
          () => {
            const current = this.db.payments[id];
            if (current.status !== 'pending') return;
            this.setPayment({
              ...current,
              status: 'failed',
              failureReasonKey: 'payment_ttl_expired',
            });
            this.setJob(jobId, { status: 'agreed' });
          },
          payment.expiresAt.getTime() - this.now().getTime(),
        );
        this.timers.add(expiryTimer);
      }

      return sessionFor(payment);
    });
  }

  /**
   * The gateway's hosted page for a pending payment of the caller's, asked
   * for again. The mock gateway has no hosted page, so it answers undefined,
   * as the app's mock does.
   */
  async getCheckoutUrl(options: { paymentId: string; jobId: string }): Promise<string | undefined> {
    await this.gate();
    const payment = this.db.payments[options.paymentId];
    if (!payment || payment.jobId !== options.jobId) {
      throw new AppError(ErrorCodes.paymentNotFound);
    }
    if (payment.status !== 'pending') throw new AppError(ErrorCodes.invalidState);
    return undefined;
  }

  /** The simulated webhook above is what moves the payment; verifying only
   * reports where it is, as the server does inside its throttle window. */
  async verifyPayment(paymentId: string): Promise<PaymentVerification> {
    await this.gate();
    const payment = this.db.payments[paymentId];
    if (!payment) throw new AppError(ErrorCodes.paymentNotFound);
    return { status: payment.status, underReview: false };
  }
}

/** Straight-line demo route (Lekki → Admiralty) for the tracking stream. */
const TRACK_START: GeoPoint = { latitude: 6.4281, longitude: 3.4219 };
const TRACK_END: GeoPoint = { latitude: 6.4311, longitude: 3.4359 };
const TRACK_STEPS = 30;

export class MockTrackingRepository extends MockRepo {
  /**
   * Live provider location for an active job (Realtime Broadcast on the
   * backend; sampled mock ticks for now). Emits every 2s for 30 steps.
   */
  watchProviderLocation(jobId: string, onChange: (position: LivePosition) => void): Unsubscribe {
    let step = 0;
    const timer = setInterval(() => {
      step = Math.min(step + 1, TRACK_STEPS);
      const t = step / TRACK_STEPS;
      onChange({
        point: {
          latitude: TRACK_START.latitude + (TRACK_END.latitude - TRACK_START.latitude) * t,
          longitude: TRACK_START.longitude + (TRACK_END.longitude - TRACK_START.longitude) * t,
        },
        at: new Date(),
      });
      if (step >= TRACK_STEPS) clearInterval(timer);
    }, 2000);
    return () => clearInterval(timer);
  }
}

/** Chat is open while the parties are in contact or the job is executing. */
const CHAT_OPEN_STATUSES: ReadonlySet<JobStatus> = new Set([
  'paid_held',
  'assigned',
  'en_route',
  'arrived',
  'in_progress',
  'completed_by_provider',
]);

const CHAT_AFTER_CONFIRM_STATUSES: ReadonlySet<JobStatus> = new Set([
  'confirmed',
  'settled',
  'closed',
  'disputed',
]);

const CHAT_WINDOW_AFTER_CONFIRM_MS = 24 * 3_600_000;

export class MockChatRepository extends MockRepo {
  constructor(db: MockDatabase, behavior: MockBehavior) {
    super(db, behavior);
  }

  /**
   * Chat opens at PAID_HELD and closes 24h after confirmation — unless a
   * dispute is open, which keeps the thread alive for evidence.
   */
  private isChatOpen(job: JobRequest): boolean {
    if (CHAT_OPEN_STATUSES.has(job.status)) return true;
    const dispute = this.db.disputes[job.id];
    const disputeOpen =
      dispute !== undefined && (dispute.status === 'open' || dispute.status === 'in_review');
    if (disputeOpen && CHAT_AFTER_CONFIRM_STATUSES.has(job.status)) return true;
    if (CHAT_AFTER_CONFIRM_STATUSES.has(job.status)) {
      const confirmedAt = this.db.jobConfirmedAt[job.id];
      if (
        confirmedAt &&
        this.now().getTime() - confirmedAt.getTime() < CHAT_WINDOW_AFTER_CONFIRM_MS
      ) {
        return true;
      }
    }
    return false;
  }

  /** Emits the full message list immediately, then on every change. `mayBegin` spares the server
   * a question and changes nothing here. */
  watchMessages(
    jobId: string,
    onChange: (messages: ChatMessage[]) => void,
    _options: { mayBegin?: boolean } = {},
  ): Unsubscribe {
    onChange([...(this.db.chats[jobId] ?? [])]);
    return this.db.chatEvents.subscribe((changedJobId) => {
      if (changedJobId === jobId) onChange([...(this.db.chats[jobId] ?? [])]);
    });
  }

  private validatePayload(
    type: ChatMessageType,
    payload: { text?: string; mediaPath?: string; location?: GeoPoint; offerId?: string },
  ): void {
    switch (type) {
      case 'text':
        if (!payload.text || payload.text.trim() === '') {
          throw new AppError(ErrorCodes.invalidState);
        }
        return;
      case 'image':
      case 'voice_note':
        if (!payload.mediaPath) throw new AppError(ErrorCodes.invalidState);
        return;
      case 'location':
        if (!payload.location) throw new AppError(ErrorCodes.invalidState);
        return;
      case 'offer_card':
        if (!payload.offerId) throw new AppError(ErrorCodes.invalidState);
        return;
      case 'system':
        // System messages are server-authored only.
        throw new AppError(ErrorCodes.permissionDenied);
    }
  }

  async sendMessage(options: {
    jobId: string;
    type: ChatMessageType;
    idempotencyKey: string;
    text?: string;
    mediaPath?: string;
    location?: GeoPoint;
    offerId?: string;
  }): Promise<ChatMessage> {
    await this.gate();
    const { jobId, type, idempotencyKey, ...payload } = options;
    return this.idempotent(
      `chatSend:${jobId}`,
      idempotencyKey,
      `${type}|${payload.text ?? ''}|${payload.mediaPath ?? ''}`,
      () => {
        const job = this.db.requests[jobId];
        if (!job) throw new AppError(ErrorCodes.unknown);
        if (job.customerId !== this.currentUser.id && !doesJob(job, this.currentUser.id)) {
          throw new AppError(ErrorCodes.permissionDenied);
        }
        if (!this.isChatOpen(job)) throw new AppError(ErrorCodes.chatClosed);
        this.validatePayload(type, payload);
        // The trigger on `messages`: between these two nobody writes, not even a worker sent by one.
        if (job.providerId && this.isBlockedPair(job.customerId, job.providerId)) {
          throw new AppError(ErrorCodes.blocked);
        }
        const message: ChatMessage = {
          id: `msg-${Date.now()}`,
          jobId,
          senderId: this.currentUser.id,
          type,
          createdAt: this.now(),
          text: payload.text,
          mediaPath: payload.mediaPath,
          location: payload.location,
          offerId: payload.offerId,
        };
        (this.db.chats[jobId] ??= []).push(message);
        this.db.chatEvents.emit(jobId);
        return message;
      },
    );
  }

  /** Read receipts: marks the counterparty's messages as read. */
  async markMessagesRead(jobId: string, idempotencyKey: string): Promise<void> {
    await this.gate();
    return this.idempotent(`chatRead:${jobId}`, idempotencyKey, '', () => {
      const messages = this.db.chats[jobId] ?? [];
      const at = this.now();
      let changed = false;
      for (let i = 0; i < messages.length; i++) {
        if (messages[i].senderId !== this.currentUser.id && !messages[i].readAt) {
          messages[i] = { ...messages[i], readAt: at };
          changed = true;
        }
      }
      if (changed) this.db.chatEvents.emit(jobId);
    });
  }
}

const RATEABLE: ReadonlySet<JobStatus> = new Set(['confirmed', 'settled', 'closed']);

export class MockRatingRepository extends MockRepo {
  /**
   * Ratings are blind: each party's rating becomes visible to the other only
   * after both have rated or the blind window ends (server-side). This
   * repository only ever returns the current user's own rating.
   */
  async getMyRatingForJob(jobId: string): Promise<Rating | undefined> {
    await this.gate();
    const user = this.currentUser;
    return (this.db.ratings[jobId] ?? []).find((r) => r.raterId === user.id);
  }

  /** One rating per party per job; stars 1–5; rateable states only. */
  async submitRating(options: {
    jobId: string;
    stars: number;
    idempotencyKey: string;
    tagKeys?: string[];
    comment?: string;
  }): Promise<Rating> {
    await this.gate();
    const { jobId, stars, idempotencyKey, tagKeys = [], comment } = options;
    return this.idempotent(
      `submitRating:${jobId}`,
      idempotencyKey,
      `${stars}|${tagKeys.join(',')}|${comment ?? ''}`,
      () => {
        const user = this.currentUser;
        const job = this.db.requests[jobId];
        if (!job) throw new AppError(ErrorCodes.unknown);
        const isCustomer = job.customerId === user.id;
        if (!isCustomer && !doesJob(job, user.id)) {
          throw new AppError(ErrorCodes.permissionDenied);
        }
        if (!RATEABLE.has(job.status) || stars < 1 || stars > 5) {
          throw new AppError(ErrorCodes.invalidState);
        }
        const list = (this.db.ratings[jobId] ??= []);
        if (list.some((r) => r.raterId === user.id)) {
          throw new AppError(ErrorCodes.invalidState);
        }
        const rating: Rating = {
          id: `rating-${Date.now()}`,
          jobId,
          raterId: user.id,
          rateeId: isCustomer ? ((job.workerId ?? job.providerId) as string) : job.customerId,
          stars,
          tagKeys,
          comment,
          createdAt: this.now(),
        };
        list.push(rating);
        return rating;
      },
    );
  }
}

const PIN_STATUSES: ReadonlySet<JobStatus> = new Set(['assigned', 'en_route', 'arrived', 'in_progress']);

/** The states get_shared_trip answers in, and those in which it carries the provider's position. */
const SHARED_TRIP_STATUSES: ReadonlySet<JobStatus> = new Set([
  'assigned',
  'en_route',
  'arrived',
  'in_progress',
  'completed_by_provider',
]);
const POSITION_STATUSES: ReadonlySet<JobStatus> = new Set(['en_route', 'arrived', 'in_progress']);

export class MockSafetyRepository extends MockRepo {
  constructor(db: MockDatabase, behavior: MockBehavior) {
    super(db, behavior);
  }

  private participantJob(jobId: string): JobRequest {
    const user = this.currentUser;
    const job = this.db.requests[jobId];
    if (!job) throw new AppError(ErrorCodes.unknown);
    if (job.customerId !== user.id && !doesJob(job, user.id)) {
      throw new AppError(ErrorCodes.permissionDenied);
    }
    return job;
  }

  /**
   * SOS is naturally idempotent: a second trigger while one is active
   * returns the same alert rather than piling up alerts.
   */
  async triggerSos(options: {
    jobId: string;
    idempotencyKey: string;
    location?: GeoPoint;
  }): Promise<SosAlert> {
    await this.gate();
    const { jobId, idempotencyKey, location } = options;
    // The job alone names the press, as in `raise_sos`: a retry with another position is the same.
    return this.idempotent(
      `triggerSos:${jobId}`,
      idempotencyKey,
      '',
      () => {
        const user = this.currentUser;
        // As `raise_sos`: anybody on the errand, whatever its state.
        this.participantJob(jobId);
        const existing = this.db.sosAlerts[jobId];
        if (existing && existing.status === 'active') return existing;
        const alert: SosAlert = {
          id: `sos-${Date.now()}`,
          jobId,
          triggeredBy: user.id,
          status: 'active',
          createdAt: this.now(),
          location,
          // As `raise_sos` does, this only counts the user's trusted contacts: nothing messages them.
          trustedContactsNotified: (this.db.trustedContacts[user.id] ?? []).length,
        };
        this.db.sosAlerts[jobId] = alert;
        this.db.sosEvents.emit(alert);
        return alert;
      },
    );
  }

  /** Emits the open alert for a job (or undefined), then every change. */
  watchActiveSos(jobId: string, onChange: (alert: SosAlert | undefined) => void): Unsubscribe {
    const current = this.db.sosAlerts[jobId];
    onChange(current && current.status === 'active' ? current : undefined);
    return this.db.sosEvents.subscribe((a) => {
      if (a.jobId === jobId) onChange(a.status === 'active' ? a : undefined);
    });
  }

  async createTripShareLink(jobId: string, idempotencyKey: string): Promise<TripShare> {
    await this.gate();
    return this.idempotent(`tripShare:${jobId}`, idempotencyKey, '', () => {
      if (!TRIP_SHARE_STATUSES.has(this.participantJob(jobId).status)) {
        throw new AppError(ErrorCodes.invalidState);
      }
      this.stoppedShares.delete(jobId);
      const origin = typeof window === 'undefined' ? '' : window.location.origin;
      return {
        id: jobId,
        url: `${origin}/en/trip#${`mock-trip-${jobId}`.padEnd(40, '-')}`,
        expiresAt: new Date(this.now().getTime() + 3_600_000),
      };
    });
  }

  private readonly stoppedShares = new Set<string>();

  async stopTripShare(shareId: string): Promise<void> {
    await this.gate();
    this.stoppedShares.add(shareId);
  }

  /** The token is the permission: nothing here asks who is looking. */
  async getSharedTrip(token: string): Promise<SharedTrip | null> {
    await this.gate();
    const jobId = /^mock-trip-(.+?)-*$/.exec(token)?.[1];
    const job = jobId === undefined ? undefined : this.db.requests[jobId];
    if (!job || this.stoppedShares.has(job.id) || !SHARED_TRIP_STATUSES.has(job.status)) return null;
    const moving = POSITION_STATUSES.has(job.status);
    const step = (Math.floor(this.now().getTime() / 2000) % (TRACK_STEPS + 1)) / TRACK_STEPS;
    return {
      status: job.status,
      provider: moving
        ? {
            latitude: TRACK_START.latitude + (TRACK_END.latitude - TRACK_START.latitude) * step,
            longitude: TRACK_START.longitude + (TRACK_END.longitude - TRACK_START.longitude) * step,
          }
        : undefined,
      providerAt: moving ? this.now() : undefined,
      destination: job.destination?.point,
      expiresAt: new Date(this.now().getTime() + 3_600_000),
    };
  }

  async reportUser({ idempotencyKey, ...report }: UserReport & { idempotencyKey: string }): Promise<void> {
    await this.gate();
    // As the server's claim: the words are not part of it, so new words need a new key.
    await this.idempotent('reportUser', idempotencyKey, `${report.userId}|${report.requestId}|${report.reason}`, () => {
      const reporterId = this.currentUser.id;
      if (report.userId === reporterId) throw new AppError(ErrorCodes.invalidArgument);
      this.db.userReports.push({ ...report, reporterId });
      return true;
    });
  }

  async blockUser(userId: string, _reason?: ErrandReportReason): Promise<void> {
    await this.gate();
    const me = this.currentUser.id;
    if (userId === me) throw new AppError(ErrorCodes.invalidArgument);
    const mine = (this.db.blocks[me] ??= []);
    if (!mine.includes(userId)) mine.push(userId);
  }

  async unblockUser(userId: string): Promise<void> {
    await this.gate();
    const me = this.currentUser.id;
    this.db.blocks[me] = (this.db.blocks[me] ?? []).filter((id) => id !== userId);
  }

  async hasBlocked(userId: string): Promise<boolean> {
    await this.gate();
    return Boolean(this.db.blocks[this.currentUser.id]?.includes(userId));
  }
}

/**
 * Job-progress actions (mirrors JobProgressRepository). Customer scope:
 * confirmCompletion and revealHandoverPin — the provider-side verbs
 * (requestStatusChange, verifyHandoverPin, proofs) stay out of the customer
 * app.
 */
export class MockJobProgressRepository extends MockRepo {
  constructor(db: MockDatabase, behavior: MockBehavior) {
    super(db, behavior);
  }

  /**
   * Reveal-on-demand handover PIN, for the customer alone (`reveal_job_pin`). PINs are never
   * carried on the job entity, and exist only from assignment until the work is marked done.
   * Asking again issues another PIN and starts the count of wrong tries over.
   */
  async revealHandoverPin(jobId: string, kind: HandoverPinKind): Promise<string> {
    await this.gate();
    const job = this.db.requests[jobId];
    if (!job || job.customerId !== this.currentUser.id) throw new AppError(ErrorCodes.requestNotFound);
    if (!PIN_STATUSES.has(job.status)) throw new AppError(ErrorCodes.illegalTransition);
    if (kind === 'delivery' && !job.destination) throw new AppError(ErrorCodes.jobNotFound);
    const held = this.handoverPin(jobId, kind);
    if (held.shown) held.pin = String((Number(held.pin) * 7 + 111_111) % 1_000_000).padStart(6, '0');
    held.shown = true;
    held.wrongTries = 0;
    return held.pin;
  }

  /**
   * Customer confirms completion (mirrors the Dart mock): customer-only,
   * only from COMPLETED_BY_PROVIDER. The Dart mock releases no funds here —
   * settlement is a separate server-side step — so the held payment is left
   * untouched. Records the confirmation time so the chat 24h window works.
   */
  async confirmCompletion(jobId: string, idempotencyKey: string): Promise<JobRequest> {
    await this.gate();
    return this.idempotent(`confirmCompletion:${jobId}`, idempotencyKey, '', () => {
      const request = this.db.requests[jobId];
      if (!request) throw new AppError(ErrorCodes.unknown);
      if (request.customerId !== this.currentUser.id) {
        throw new AppError(ErrorCodes.permissionDenied);
      }
      if (request.status !== 'completed_by_provider') {
        throw new AppError(ErrorCodes.invalidState);
      }
      const confirmedAt = this.now();
      const updated: JobRequest = { ...request, status: 'confirmed' };
      this.db.requests[jobId] = updated;
      this.db.jobConfirmedAt[jobId] = confirmedAt;
      this.db.jobEvents.emit(updated);
      return updated;
    });
  }
}

/**
 * The item float's receipt and top-up (OD-04, money-flows 3b and 3d), as the
 * app's ItemFloatRepository: the provider files the receipt or asks for more,
 * the customer approves the receipt and answers a top-up. The job row carries
 * the result, so every call returns the job as it now stands.
 */
export class MockItemFloatRepository extends MockRepo {
  constructor(db: MockDatabase, behavior: MockBehavior) {
    super(db, behavior);
  }

  private save(job: JobRequest): JobRequest {
    this.db.requests[job.id] = job;
    this.db.jobEvents.emit(job);
    return job;
  }

  /** The provider's side of the float checks, in submit_float_receipt's order. A job confirmed
   * without a receipt may still file its first one. */
  private floatJob(jobId: string, path: string | undefined): JobRequest & { itemFloat: Money } {
    const job = this.db.requests[jobId];
    if (!job || !doesJob(job, this.currentUser.id)) throw new AppError(ErrorCodes.jobNotFound);
    const firstAfterConfirm = job.status === 'confirmed' && !job.floatReceipt;
    if (job.status !== 'in_progress' && job.status !== 'completed_by_provider' && !firstAfterConfirm) {
      throw new AppError(ErrorCodes.illegalTransition);
    }
    if (job.floatReceipt?.approvedAt) throw new AppError(ErrorCodes.illegalTransition);
    const float = job.itemFloat;
    if (!float || float.amountMinor <= 0) throw new AppError(ErrorCodes.noItemFloat);
    if (path !== undefined && !path.startsWith(`${jobId}/`)) {
      throw new AppError(ErrorCodes.invalidArgument);
    }
    return { ...job, itemFloat: float };
  }

  /** submit_float_receipt: at most the float; replaceable until approved. Nothing bought
   * needs no photo. */
  async submitReceipt(options: {
    jobId: string;
    spent: Money;
    storagePath?: string;
    idempotencyKey: string;
  }): Promise<JobRequest> {
    await this.gate();
    const { jobId, spent, storagePath, idempotencyKey } = options;
    return this.idempotent(`submitFloatReceipt:${jobId}`, idempotencyKey, String(spent.amountMinor), () => {
      const job = this.floatJob(jobId, storagePath);
      const open = job.floatTopUp?.status;
      if (open === 'requested' || open === 'approved' || open === 'paid') {
        throw new AppError(ErrorCodes.illegalTransition);
      }
      if (spent.amountMinor < 0 || spent.amountMinor > job.itemFloat.amountMinor) {
        throw new AppError(ErrorCodes.invalidArgument);
      }
      if (storagePath === undefined && spent.amountMinor > 0) {
        throw new AppError(ErrorCodes.invalidArgument);
      }
      return this.save({ ...job, floatReceipt: { spent, receiptPath: storagePath } });
    });
  }

  /** request_float_top_up: above the float, by at most the float again, once per job. */
  async requestTopUp(options: {
    jobId: string;
    spent: Money;
    storagePath: string;
    idempotencyKey: string;
  }): Promise<JobRequest> {
    await this.gate();
    const { jobId, spent, storagePath, idempotencyKey } = options;
    return this.idempotent(`requestFloatTopUp:${jobId}`, idempotencyKey, String(spent.amountMinor), () => {
      const job = this.floatJob(jobId, storagePath);
      if (job.floatTopUp) throw new AppError(ErrorCodes.floatTopUpExists);
      const float = job.itemFloat;
      if (spent.amountMinor <= float.amountMinor) throw new AppError(ErrorCodes.invalidArgument);
      const amount = spent.amountMinor - float.amountMinor;
      if (amount > float.amountMinor) throw new AppError(ErrorCodes.floatTopUpTooLarge);
      const topUp: FloatTopUp = {
        id: `topup-${Date.now().toString(36)}`,
        status: 'requested',
        float,
        spent,
        amount: { amountMinor: amount, currency: float.currency },
        receiptPath: storagePath,
        respondBy: new Date(this.now().getTime() + 24 * 3_600_000),
      };
      return this.save({ ...job, floatTopUp: topUp });
    });
  }

  /** approve_float_receipt: the customer's, once the receipt exists and no top-up is open. */
  async approveReceipt(jobId: string, idempotencyKey: string): Promise<JobRequest> {
    await this.gate();
    return this.idempotent(`approveFloatReceipt:${jobId}`, idempotencyKey, '', () => {
      const job = this.db.requests[jobId];
      if (!job || job.customerId !== this.currentUser.id) {
        throw new AppError(ErrorCodes.requestNotFound);
      }
      const open = job.floatTopUp?.status;
      if (!job.floatReceipt || job.floatReceipt.approvedAt || open === 'requested' || open === 'approved') {
        throw new AppError(ErrorCodes.illegalTransition);
      }
      return this.save({ ...job, floatReceipt: { ...job.floatReceipt, approvedAt: this.now() } });
    });
  }

  /**
   * respond_float_top_up. Approving opens the top-up's own payment; the
   * simulated gateway confirms it after `paymentConfirmDelayMs`, which files
   * the whole receipt. Declining files the receipt at the float.
   */
  async respondToTopUp(options: {
    jobId: string;
    topUpId: string;
    approve: boolean;
    idempotencyKey: string;
  }): Promise<JobRequest> {
    await this.gate();
    const { jobId, topUpId, approve, idempotencyKey } = options;
    return this.idempotent(`respondFloatTopUp:${topUpId}`, idempotencyKey, String(approve), () => {
      const job = this.db.requests[jobId];
      const topUp = job?.floatTopUp;
      if (!job || !topUp || topUp.id !== topUpId || job.customerId !== this.currentUser.id) {
        throw new AppError(ErrorCodes.floatTopUpNotFound);
      }
      if (topUp.status !== 'requested' || topUp.respondBy.getTime() <= this.now().getTime()) {
        throw new AppError(ErrorCodes.illegalTransition);
      }
      if (!approve) {
        return this.save({
          ...job,
          floatTopUp: { ...topUp, status: 'declined' },
          floatReceipt: { spent: topUp.float, receiptPath: topUp.receiptPath },
        });
      }
      // The platform bears the gateway's fees, so the charge is the difference itself.
      const id = `pay-topup-${Date.now().toString(36)}`;
      const expiresAt = new Date(this.now().getTime() + PAYMENT_TTL_MS);
      this.db.payments[id] = {
        id,
        jobId,
        amount: topUp.amount,
        method: 'card',
        status: 'pending',
        createdAt: this.now(),
        gatewayReference: `FLW-MOCK-${id}`,
        expiresAt,
      };
      const approved = this.save({
        ...job,
        floatTopUp: {
          ...topUp,
          status: 'approved',
          paymentId: id,
          payment: {
            total: topUp.amount,
            fee: { amountMinor: 0, currency: topUp.amount.currency },
            status: 'pending',
            expiresAt,
          },
        },
      });
      setTimeout(() => {
        const current = this.db.requests[jobId];
        const pending = current?.floatTopUp;
        if (!current || pending?.status !== 'approved' || pending.paymentId !== id) return;
        this.db.payments[id] = { ...this.db.payments[id], status: 'held', paidAt: this.now() };
        this.save({
          ...current,
          floatTopUp: {
            ...pending,
            status: 'paid',
            payment: pending.payment && { ...pending.payment, status: 'held' },
          },
          floatReceipt: { spent: pending.spent, receiptPath: pending.receiptPath },
        });
      }, this.behavior.paymentConfirmDelayMs);
      return approved;
    });
  }
}
