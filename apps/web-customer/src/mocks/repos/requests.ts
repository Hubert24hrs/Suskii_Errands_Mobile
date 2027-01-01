// Request + offer repositories (customer scope). Mirrors
// MockRequestRepository / MockOfferRepository and the offer-negotiation
// state machine (docs/plan/state-machines/offer-negotiation.md):
// the counterparty accepts/declines/counters, rounds and TTL come from the
// category, accepting expires siblings in one transaction, and losing
// callers get ERR_OFFER_NOT_ACTIVE / ERR_OFFER_EXPIRED /
// ERR_OFFER_NOT_YOUR_TURN.

import { roundHalfEven } from '../behavior';
import { AppError, ErrorCodes } from '../errors';
import type { MockDatabase } from '../fixtures';
import type { MockBehavior } from '../behavior';
import {
  isTerminalJobStatus,
  offerAuthor,
  type CreateRequestInput,
  type JobRequest,
  type JobStatus,
  type Money,
  type Offer,
  type OfferSide,
  type RankedOffer,
  type ServiceCategory,
  type TrustLevel,
  type UpdateRequestInput,
} from '../types';
import { MockRepo, type Unsubscribe } from './base';
import type { RequestBusinessDetails, RequestBusinessDetailsInput } from '../types';

/** As `cancel_request` on the server: an open checkout (`payment_pending`) cannot be cancelled. */
const CANCELLABLE: ReadonlySet<JobStatus> = new Set([
  'draft',
  'published',
  'offers_received',
  'negotiating',
  'agreed',
]);

/** A small stable hash for deterministic mock values. */
function hash(text: string): number {
  let h = 0;
  for (let i = 0; i < text.length; i += 1) h = (h * 31 + text.charCodeAt(i)) % 1_000_003;
  return h;
}

export class MockRequestRepository extends MockRepo {
  constructor(db: MockDatabase, behavior: MockBehavior) {
    super(db, behavior);
  }

  /** set_request_business_details: names the business on a draft (ADR-0050). */
  async setRequestBusinessDetails(input: RequestBusinessDetailsInput, idempotencyKey: string): Promise<void> {
    await this.gate();
    await this.idempotent(`requestBusiness:${input.requestId}`, idempotencyKey, JSON.stringify(input), () => {
      const request = this.db.requests[input.requestId];
      if (!request || request.customerId !== this.currentUser.id) throw new AppError(ErrorCodes.requestNotFound);
      if (request.status !== 'draft') throw new AppError(ErrorCodes.illegalTransition);
      if (input.organizationId !== null) {
        if (!this.db.organizations[input.organizationId]) throw new AppError(ErrorCodes.organizationNotFound);
        const role = this.db.orgMembers[input.organizationId]?.find((m) => m.userId === this.currentUser.id)?.role;
        if (role !== 'owner' && role !== 'dispatcher') throw new AppError(ErrorCodes.orgRoleRequired);
      }
      const phone = input.onsiteContactPhone?.replace(/[\s-]/g, '');
      if (
        (input.poReference?.length ?? 0) > 60 ||
        (input.costCenter?.length ?? 0) > 60 ||
        (input.onsiteContactName?.length ?? 0) > 80 ||
        (phone && !/^\+?[0-9]{7,15}$/.test(phone))
      ) {
        throw new AppError(ErrorCodes.invalidArgument);
      }
      if (input.organizationId === null) delete this.db.requestBusiness[input.requestId];
      else this.db.requestBusiness[input.requestId] = input;
      return input.requestId;
    });
  }

  async getRequestBusinessDetails(jobId: string): Promise<RequestBusinessDetails | null> {
    await this.gate();
    const d = this.db.requestBusiness[jobId];
    const request = this.db.requests[jobId];
    if (!d || d.organizationId === null || !request) return null;
    // As the policy: the customer, whoever does the paid errand, and the people who order for the business.
    const role = this.db.orgMembers[d.organizationId]?.find((m) => m.userId === this.currentUser.id)?.role;
    if (!this.mayRead(request) && role !== 'owner' && role !== 'dispatcher') return null;
    return {
      organizationId: d.organizationId,
      organizationName: this.db.organizations[d.organizationId]?.name ?? null,
      poReference: d.poReference ?? null,
      costCenter: d.costCenter ?? null,
      onsiteContactName: d.onsiteContactName ?? null,
      onsiteContactPhone: d.onsiteContactPhone ?? null,
    };
  }

  /** As the server: also the paid errands this person does for others. */
  async getMyActiveJobs(): Promise<JobRequest[]> {
    await this.gate();
    return Object.values(this.db.requests)
      .filter((r) => this.mayRead(r) && !isTerminalJobStatus(r.status))
      .sort((a, b) => b.createdAt.getTime() - a.createdAt.getTime());
  }

  async getMyRequestHistory(options?: {
    cursor?: string;
    limit?: number;
  }): Promise<JobRequest[]> {
    await this.gate();
    const cursor = options?.cursor;
    return Object.values(this.db.requests)
      .filter((r) => this.mayRead(r) && isTerminalJobStatus(r.status))
      .filter((r) => cursor === undefined || r.createdAt.toISOString() < cursor)
      .sort((a, b) => b.createdAt.getTime() - a.createdAt.getTime())
      .slice(0, options?.limit ?? 20);
  }

  /** Emits the current job (if any) immediately, then every change. */
  watchJob(jobId: string, onChange: (job: JobRequest) => void, onMissing?: () => void): Unsubscribe {
    const tell = () => {
      const job = this.db.requests[jobId];
      if (job && !this.isVisitor && this.mayRead(job)) onChange(job);
      else onMissing?.();
    };
    tell();
    return this.db.jobEvents.subscribe((r) => {
      if (r.id === jobId) tell();
    });
  }

  /**
   * Always creates a DRAFT. Unverified customers may draft (and use the
   * concierge); verification gates publishing, not creating.
   */
  async createRequest(
    input: CreateRequestInput,
    idempotencyKey: string,
  ): Promise<JobRequest> {
    await this.gate();
    // Asked again under its key nothing is done, but the errand is read back as it is now.
    const written = await this.idempotent('createRequest', idempotencyKey, JSON.stringify(input), () => {
      // As the server: a time that has passed, or is over 92 days ahead, is refused.
      const ahead = input.scheduledAt && input.scheduledAt.getTime() - this.now().getTime();
      if (ahead !== undefined && (ahead <= 0 || ahead > 92 * 86_400_000)) {
        throw new AppError(ErrorCodes.invalidArgument);
      }
      const user = this.currentUser;
      const id = `req-${Date.now()}`;
      const request: JobRequest = {
        id,
        customerId: user.id,
        categoryId: input.categoryId,
        isCustomCategory: input.isCustomCategory ?? false,
        description: input.description,
        mediaPaths: input.mediaPaths ?? [],
        pickup: input.pickup,
        destination: input.destination,
        urgency: input.urgency ?? 'standard',
        status: 'draft',
        createdAt: this.now(),
        scheduledAt: input.scheduledAt,
        preferredPrice: input.preferredPrice,
        itemFloat: input.itemFloat,
        declaredValue: input.declaredValue,
      };
      this.db.requests[id] = request;
      this.db.jobEvents.emit(request);
      return id;
    });
    return this.db.requests[written];
  }

  /** Edits a draft. Anything past draft is a server-side ERR_INVALID_STATE. */
  async updateDraft(
    jobId: string,
    patch: UpdateRequestInput,
    idempotencyKey: string,
  ): Promise<JobRequest> {
    await this.gate();
    return this.idempotent(`updateDraft:${jobId}`, idempotencyKey, JSON.stringify(patch), () => {
      const request = this.db.requests[jobId];
      if (!request || request.customerId !== this.currentUser.id) {
        throw new AppError(ErrorCodes.unknown);
      }
      if (request.status !== 'draft') {
        throw new AppError(ErrorCodes.invalidState);
      }
      const updated: JobRequest = { ...request, ...patch };
      this.db.requests[jobId] = updated;
      this.db.jobEvents.emit(updated);
      return updated;
    });
  }

  /**
   * DRAFT → PUBLISHED. Throws ERR_VERIFICATION_REQUIRED only where a country
   * requires customer verification (off by default), so the UI routes to it.
   */
  async publishRequest(jobId: string, idempotencyKey: string): Promise<JobRequest> {
    await this.gate();
    await this.idempotent(`publishRequest:${jobId}`, idempotencyKey, '', () => {
      const user = this.currentUser;
      const request = this.db.requests[jobId];
      if (!request || request.customerId !== user.id) throw new AppError(ErrorCodes.requestNotFound);
      if (request.status !== 'draft') throw new AppError(ErrorCodes.illegalTransition);
      if (this.behavior.customerVerificationRequired && user.customerVerification !== 'verified') {
        throw new AppError(ErrorCodes.verificationRequired);
      }
      const updated: JobRequest = {
        ...request,
        status: 'published',
        expiresAt: new Date(this.now().getTime() + 4 * 3_600_000),
      };
      this.db.requests[jobId] = updated;
      this.db.jobEvents.emit(updated);
      return jobId;
    });
    return this.db.requests[jobId];
  }

  /** Cancellation is a server decision (fees depend on state and timing). */
  async cancelRequest(
    jobId: string,
    reasonKey: string,
    idempotencyKey: string,
  ): Promise<JobRequest> {
    await this.gate();
    return this.idempotent(`cancelRequest:${jobId}`, idempotencyKey, reasonKey, () => {
      const request = this.db.requests[jobId];
      if (!request) throw new AppError(ErrorCodes.requestNotFound);
      if (!CANCELLABLE.has(request.status)) {
        throw new AppError(ErrorCodes.jobNotCancellable);
      }
      const updated: JobRequest = { ...request, status: 'cancelled' };
      this.db.requests[jobId] = updated;
      this.db.jobEvents.emit(updated);
      return updated;
    });
  }
}

/** Simulated incoming-offer candidates (provider, rating, trust, ×base, m, min). */
const OFFER_CANDIDATES: ReadonlyArray<
  readonly [string, string, number, TrustLevel, number, number, number]
> = [
  ['provider-ngozi', 'Ngozi Adeyemi', 4.9, 'elite', 1.05, 1500, 9],
  ['provider-kwame', 'Kwame Asante', 4.6, 'verified', 0.92, 3100, 18],
  ['provider-musa', 'Musa Bello', 4.7, 'verified', 1.18, 800, 6],
];

const COLLECTING: ReadonlySet<JobStatus> = new Set([
  'published',
  'offers_received',
  'negotiating',
]);

/**
 * Deterministic stand-in reputation rows the real `rank_offers` would read
 * (rating counts and completion rates are server-owned aggregates). Providers
 * absent from this table are treated as unrated — the same neutral 0.6 the
 * contract gives them.
 */
const PROVIDER_REPUTATION: Readonly<
  Record<string, { ratingCount: number; completionRateBps: number }>
> = {
  'provider-ngozi': { ratingCount: 212, completionRateBps: 9850 },
  'provider-kwame': { ratingCount: 47, completionRateBps: 9400 },
  'provider-musa': { ratingCount: 89, completionRateBps: 9600 },
  'provider-swift': { ratingCount: 340, completionRateBps: 9900 },
};

export class MockOfferRepository extends MockRepo {
  constructor(db: MockDatabase, behavior: MockBehavior) {
    super(db, behavior);
  }

  private category(categoryId: string): ServiceCategory {
    return (
      this.db.categories.find((c) => c.id === categoryId) ??
      this.db.categories[this.db.categories.length - 1]
    );
  }

  private offerTtlMs(categoryId: string): number {
    return (
      this.behavior.offerTtlOverrideMs ??
      this.category(categoryId).offerTtlSeconds * 1000
    );
  }

  private maxRounds(categoryId: string): number {
    return this.category(categoryId).maxCounterRounds;
  }

  /**
   * Emits the offer list immediately, then on every change. While the
   * request is collecting, 2–3 simulated incoming offers arrive staggered;
   * a TTL worker flips pending offers past expiresAt to expired (a
   * countered row is history and stays as it is).
   * All timers are per-subscription and cancelled on unsubscribe.
   */
  watchOffers(requestId: string, onChange: (offers: Offer[]) => void): Unsubscribe {
    const timers = new Set<ReturnType<typeof setTimeout>>();
    const emit = () =>
      onChange(
        (this.db.offers[requestId] ?? []).map((o) => ({
          ...o,
          providerRatingCount: PROVIDER_REPUTATION[o.providerId]?.ratingCount ?? 0,
          providerJobsCompleted: this.db.providers[o.providerId]?.completedJobs ?? 0,
        })),
      );
    emit();

    const request = this.db.requests[requestId];
    if (request && COLLECTING.has(request.status)) {
      const existing = this.db.offers[requestId] ?? [];
      const base = request.preferredPrice ?? { amountMinor: 400000, currency: 'NGN' };
      const candidates = OFFER_CANDIDATES.filter(
        (c) => !existing.some((o) => o.providerId === c[0]),
      );
      candidates.forEach((c, i) => {
        const delay = this.behavior.offerArrivalDelaysMs[i];
        if (delay === undefined) return;
        const timer = setTimeout(() => {
          const current = this.db.requests[requestId];
          if (!current || !COLLECTING.has(current.status)) return;
          const amount: Money = {
            amountMinor: Math.round(base.amountMinor * c[4]),
            currency: base.currency,
          };
          const offer: Offer = {
            id: `offer-live-${Date.now()}-${i}`,
            requestId,
            providerId: c[0],
            providerName: c[1],
            providerRating: c[2],
            providerTrustLevel: c[3],
            providerVerified: true,
            amount,
            status: 'pending',
            round: 1,
            createdAt: this.now(),
            message: 'I can start immediately.',
            distanceMeters: c[5],
            etaMinutes: c[6],
            expiresAt: new Date(this.now().getTime() + this.offerTtlMs(current.categoryId)),
          };
          (this.db.offers[requestId] ??= []).push(offer);
          this.db.offerEvents.emit(offer);
          // State machine: first offer moves PUBLISHED → OFFERS_RECEIVED.
          if (current.status === 'published') {
            const updated: JobRequest = { ...current, status: 'offers_received' };
            this.db.requests[requestId] = updated;
            this.db.jobEvents.emit(updated);
          }
          emit();
        }, delay);
        timers.add(timer);
      });
    }

    // TTL worker: expiry has no client entry point — this plays the
    // scheduled worker, evaluating against the server clock.
    const ttlWorker = setInterval(() => {
      const list = this.db.offers[requestId];
      if (!list) return;
      let changed = false;
      for (let i = 0; i < list.length; i++) {
        const o = list[i];
        if (o.status === 'pending' && o.expiresAt && o.expiresAt.getTime() < this.now().getTime()) {
          list[i] = { ...o, status: 'expired' };
          this.db.offerEvents.emit(list[i]);
          changed = true;
        }
      }
      if (changed) emit();
    }, 500);
    timers.add(ttlWorker);

    return () => {
      for (const t of timers) {
        clearTimeout(t);
        clearInterval(t);
      }
      timers.clear();
    };
  }

  /**
   * Stand-in for `rank_offers`: ranks the request's live offers (pending or
   * countered) with the contract's shape — half the weight is price relative
   * to the offers on the table, half reputation; unrated providers score a
   * neutral 0.6 reputation, same as the server. The returned order IS the
   * ranking. Deterministic for a given database state.
   */
  async getRankedOffers(requestId: string): Promise<RankedOffer[]> {
    await this.gate();
    const request = this.db.requests[requestId];
    if (!request || request.customerId !== this.currentUser.id) {
      throw new AppError(ErrorCodes.unknown);
    }
    // One row per thread: a countered row has been answered by a newer one.
    const live = (this.db.offers[requestId] ?? []).filter((o) => o.status === 'pending');
    if (live.length === 0) return [];
    const minAmount = Math.min(...live.map((o) => o.amount.amountMinor));
    const ranked: RankedOffer[] = live.map((offer) => {
      const reputation = PROVIDER_REPUTATION[offer.providerId] ?? {
        ratingCount: 0,
        completionRateBps: 0,
      };
      const priceScore = minAmount / offer.amount.amountMinor;
      const ratingScore =
        reputation.ratingCount === 0 ? 0.6 : offer.providerRating / 5;
      return {
        offerId: offer.id,
        providerId: offer.providerId,
        displayName: offer.providerName,
        amount: { ...offer.amount },
        score: Math.round((0.5 * priceScore + 0.5 * ratingScore) * 1000) / 1000,
        ratingAvg: offer.providerRating,
        ratingCount: reputation.ratingCount,
        completionRate: reputation.completionRateBps / 10000,
        factors: {
          cheapest: offer.amount.amountMinor === minAmount,
          newProvider: reputation.ratingCount === 0,
          offersCompared: live.length,
        },
        // A stable stand-in in the server's half-kilometre steps.
        distanceKm: Math.max(1, Math.round((800 + hash(offer.providerId) % 7000) / 500)) * 0.5,
      };
    });
    ranked.sort((a, b) => b.score - a.score || a.offerId.localeCompare(b.offerId));
    return ranked;
  }

  private find(offerId: string): { requestId: string; index: number; offer: Offer } {
    for (const [requestId, list] of Object.entries(this.db.offers)) {
      const index = list.findIndex((o) => o.id === offerId);
      if (index >= 0) return { requestId, index, offer: list[index] };
    }
    throw new AppError(ErrorCodes.unknown);
  }

  /** Throws the right "this offer is not actionable" error. */
  private assertActionable(offer: Offer, requestId: string): void {
    const list = this.db.offers[requestId] ?? [];
    const siblingAccepted = list.some((o) => o.id !== offer.id && o.status === 'accepted');
    if (siblingAccepted) {
      throw new AppError(ErrorCodes.offerNotActive);
    }
    // The server's turn rule comes first: only the side that did not write
    // a row may answer it.
    if (this.callerSide(offer) === offerAuthor(offer)) {
      throw new AppError(ErrorCodes.offerNotYourTurn);
    }
    if (
      offer.status === 'expired' ||
      (offer.expiresAt !== undefined && offer.expiresAt.getTime() < this.now().getTime())
    ) {
      throw new AppError(ErrorCodes.offerExpired);
    }
    if (offer.status !== 'pending') {
      throw new AppError(ErrorCodes.offerNotActive);
    }
  }

  /** The server answers by who is calling: the offer's provider, or the request's customer. */
  private callerSide(offer: Offer): OfferSide {
    return offer.providerId === this.currentUser.id ? 'provider' : 'customer';
  }

  /**
   * The server model (counter_offer): the answered row is marked `countered`
   * and keeps its amount; the counter is a NEW pending row authored by the
   * countering side, one round higher, with a fresh TTL.
   */
  private insertCounter(
    requestId: string,
    index: number,
    author: OfferSide,
    amount: Money,
    message: string | undefined,
    categoryId: string,
  ): Offer {
    const list = this.db.offers[requestId];
    const answered: Offer = { ...list[index], status: 'countered' };
    list[index] = answered;
    const counter: Offer = {
      ...answered,
      id: `${answered.id}-r${answered.round + 1}`,
      status: 'pending',
      authorSide: author,
      amount,
      message,
      round: answered.round + 1,
      createdAt: this.now(),
      expiresAt: new Date(this.now().getTime() + this.offerTtlMs(categoryId)),
    };
    list.push(counter);
    this.db.offerEvents.emit(answered);
    this.db.offerEvents.emit(counter);
    return counter;
  }

  /** One transaction: accept, expire all siblings, agree the job. */
  async acceptOffer(offerId: string, idempotencyKey: string): Promise<Offer> {
    await this.gate();
    return this.idempotent(`acceptOffer:${offerId}`, idempotencyKey, '', () => {
      const { requestId, index, offer } = this.find(offerId);
      this.assertActionable(offer, requestId);
      const list = this.db.offers[requestId];
      const accepted: Offer = { ...offer, status: 'accepted' };
      list[index] = accepted;
      for (let i = 0; i < list.length; i++) {
        if (i !== index && list[i].status === 'pending') {
          list[i] = { ...list[i], status: 'expired' };
        }
      }
      const request = this.db.requests[requestId];
      const updated: JobRequest = {
        ...request,
        status: 'agreed',
        agreedPrice: accepted.amount,
        providerId: accepted.providerId,
      };
      this.db.requests[requestId] = updated;
      this.db.jobEvents.emit(updated);
      this.db.offerEvents.emit(accepted);
      return accepted;
    });
  }

  async declineOffer(offerId: string, idempotencyKey: string): Promise<Offer> {
    await this.gate();
    return this.idempotent(`declineOffer:${offerId}`, idempotencyKey, '', () => {
      const { requestId, index, offer } = this.find(offerId);
      this.assertActionable(offer, requestId);
      const declined: Offer = { ...offer, status: 'declined' };
      this.db.offers[requestId][index] = declined;
      this.db.offerEvents.emit(declined);
      return declined;
    });
  }

  /**
   * Either side counters the other's pending offer. When the customer
   * counters, the mock provider then accepts (≥90% of its ask), counters
   * back at the midpoint, or declines when rounds run out.
   */
  async counterOffer(options: {
    offerId: string;
    amount: Money;
    idempotencyKey: string;
    message?: string;
  }): Promise<Offer> {
    await this.gate();
    const { offerId, amount, idempotencyKey, message } = options;
    return this.idempotent(
      `counterOffer:${offerId}`,
      idempotencyKey,
      `${amount.amountMinor} ${amount.currency}|${message ?? ''}`,
      () => {
        const { requestId, index, offer } = this.find(offerId);
        const request = this.db.requests[requestId];
        if (!request) throw new AppError(ErrorCodes.unknown);
        if (this.isBlockedPair(request.customerId, offer.providerId)) throw new AppError(ErrorCodes.blocked);
        const categoryId = request.categoryId;
        if (offer.round >= this.maxRounds(categoryId)) {
          throw new AppError(ErrorCodes.offerRoundsExhausted);
        }
        this.assertActionable(offer, requestId);
        if (amount.amountMinor <= 0 || !Number.isSafeInteger(amount.amountMinor)) {
          throw new AppError(ErrorCodes.priceOutOfRange);
        }
        const side = this.callerSide(offer);
        const counter = this.insertCounter(requestId, index, side, amount, message, categoryId);
        if (side === 'provider') return counter;
        const providerAsk = offer.amount.amountMinor;
        if (request.status === 'offers_received' || request.status === 'published') {
          const negotiating: JobRequest = { ...request, status: 'negotiating' };
          this.db.requests[requestId] = negotiating;
          this.db.jobEvents.emit(negotiating);
        }
        this.scheduleProviderResponse(requestId, counter.id, providerAsk, categoryId);
        return counter;
      },
    );
  }

  /**
   * The mock counterparty. Server-side: it acts on the customer's counter
   * after a delay — accept at ≥90% of its ask, counter at the midpoint while
   * rounds remain, otherwise decline.
   */
  private scheduleProviderResponse(
    requestId: string,
    offerId: string,
    providerAsk: number,
    categoryId: string,
  ): void {
    setTimeout(() => {
      const list = this.db.offers[requestId];
      const index = list?.findIndex((o) => o.id === offerId) ?? -1;
      if (!list || index < 0) return;
      const offer = list[index];
      // Only a still-live customer counter is actionable (customer may have
      // withdrawn; expiry worker may have fired).
      if (offer.status !== 'pending' || offerAuthor(offer) !== 'customer') return;
      const request = this.db.requests[requestId];
      if (!request || !COLLECTING.has(request.status)) return;
      if (offer.amount.amountMinor >= roundHalfEven(providerAsk * 9, 10)) {
        // Provider accepts the customer's counter — same transaction shape
        // as acceptOffer: expire siblings, agree the job, set the PIN.
        const accepted: Offer = { ...offer, status: 'accepted' };
        list[index] = accepted;
        for (let i = 0; i < list.length; i++) {
          if (i !== index && list[i].status === 'pending') {
            list[i] = { ...list[i], status: 'expired' };
          }
        }
        const updated: JobRequest = {
          ...request,
          status: 'agreed',
          agreedPrice: accepted.amount,
          providerId: accepted.providerId,
        };
        this.db.requests[requestId] = updated;
        this.db.jobEvents.emit(updated);
        this.db.offerEvents.emit(accepted);
        return;
      }
      if (offer.round < this.maxRounds(categoryId)) {
        const counterAmount: Money = {
          amountMinor: roundHalfEven(providerAsk + offer.amount.amountMinor, 2),
          currency: offer.amount.currency,
        };
        this.insertCounter(requestId, index, 'provider', counterAmount, 'Meet me in the middle.', categoryId);
        return;
      }
      const declined: Offer = { ...offer, status: 'declined' };
      list[index] = declined;
      this.db.offerEvents.emit(declined);
    }, this.behavior.providerResponseDelayMs);
  }

  /**
   * Author pulls a pending offer: the provider their own offer, the customer
   * their own counter. Withdrawing the other side's row is
   * ERR_OFFER_NOT_YOUR_TURN.
   */
  async withdrawOffer(offerId: string, idempotencyKey: string): Promise<Offer> {
    await this.gate();
    return this.idempotent(`withdrawOffer:${offerId}`, idempotencyKey, '', () => {
      const { requestId, index, offer } = this.find(offerId);
      if (this.callerSide(offer) !== offerAuthor(offer)) {
        throw new AppError(ErrorCodes.offerNotYourTurn);
      }
      if (offer.status !== 'pending') throw new AppError(ErrorCodes.offerNotActive);
      const withdrawn: Offer = { ...offer, status: 'withdrawn' };
      this.db.offers[requestId][index] = withdrawn;
      this.db.offerEvents.emit(withdrawn);
      return withdrawn;
    });
  }

  /** The customer drops the bid they picked: their live counter is withdrawn. */
  async releasePick(requestId: string, idempotencyKey: string): Promise<boolean> {
    await this.gate();
    return this.idempotent(`releasePick:${requestId}`, idempotencyKey, '', () => {
      const offers = this.db.offers[requestId] ?? [];
      let released = false;
      offers.forEach((offer, index) => {
        if (offer.status === 'pending' && offerAuthor(offer) === 'customer') {
          offers[index] = { ...offer, status: 'withdrawn' };
          this.db.offerEvents.emit(offers[index]);
          released = true;
        }
      });
      return released;
    });
  }
}
