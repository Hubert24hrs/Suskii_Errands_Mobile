// Wallet, referral, promo, dispute, support and settings repositories
// (customer scope). All balances, refunds and resolutions are
// server-decided; the client only requests and renders.

import { doesJob, isOnErrand, wasGivenJob } from '../../lib/jobPeople';
import { isUsablePayoutAccount } from '../../lib/payoutAccounts';
import { referralCodeFrom, referralShareLink } from '../../lib/referralLink';
import { AppError, ErrorCodes } from '../errors';
import type { MockDatabase } from '../fixtures';
import type { MockBehavior } from '../behavior';
import type {
  Dispute,
  DisputeRole,
  JobStatus,
  Money,
  NotificationPreferences,
  Promo,
  ReferralSummary,
  SupportTicket,
  TrustedContact,
  WalletSummary,
  WalletTransaction,
  WalletTransactionStatus,
} from '../types';
import { MockRepo, type Unsubscribe } from './base';

export class MockWalletRepository extends MockRepo {
  constructor(db: MockDatabase, behavior: MockBehavior) {
    super(db, behavior);
  }

  private currency(): string {
    return this.db.countryPacks[this.currentUser.countryCode]?.currencyCode ?? 'NGN';
  }

  async getSummary(): Promise<WalletSummary> {
    await this.gate();
    return (
      this.db.wallets[this.currentUser.id] ?? {
        available: { amountMinor: 0, currency: this.currency() },
        pending: { amountMinor: 0, currency: this.currency() },
      }
    );
  }

  async getTransactions(options?: {
    cursor?: string;
    limit?: number;
  }): Promise<WalletTransaction[]> {
    await this.gate();
    const limit = options?.limit ?? 20;
    const sorted = [...(this.db.walletTransactions[this.currentUser.id] ?? [])].sort(
      (a, b) => b.createdAt.getTime() - a.createdAt.getTime(),
    );
    // Cursor is the last row's createdAt (ISO-8601) — an opaque page token,
    // matching the Supabase impl's created_at keyset.
    const all = options?.cursor
      ? sorted.filter((t) => t.createdAt.getTime() < Date.parse(options.cursor!))
      : sorted;
    return all.slice(0, limit);
  }

  /** Withdrawals require KYC + name-matched payout account (server-enforced). */
  async requestWithdrawal(
    amount: Money,
    idempotencyKey: string,
  ): Promise<WalletTransaction> {
    await this.gate();
    // Paid to the default account, which must be verified (server rule).
    const payoutTo = (this.db.payoutAccounts[this.currentUser.id] ?? []).find(
      (a) => a.isDefault && isUsablePayoutAccount(a),
    );
    return this.idempotent(
      'walletWithdrawal',
      idempotencyKey,
      // The server ties the key to the account as well.
      `${amount.amountMinor} ${amount.currency} ${payoutTo?.id}`,
      async () => {
        if (payoutTo === undefined) throw new AppError(ErrorCodes.payoutAccountNotFound);
        const summary = await this.getSummary();
        const pack = this.db.countryPacks[this.currentUser.countryCode];
        const min = pack?.minWithdrawal;
        if (
          min &&
          min.currency === amount.currency &&
          amount.amountMinor < min.amountMinor
        ) {
          throw new AppError(ErrorCodes.withdrawalBelowMinimum);
        }
        if (amount.amountMinor > summary.available.amountMinor) {
          throw new AppError(ErrorCodes.insufficientBalance);
        }
        // Finance-approval threshold, per currency (like the backend's
        // per-country rule — not a hard-coded USD check). Above it the
        // withdrawal still SUCCEEDS with an awaiting-approval status
        // (contracts: withdrawal_status = 'awaiting_approval') — it is not
        // an error.
        const threshold = this.behavior.withdrawalApprovalThresholds[amount.currency];
        const status: WalletTransactionStatus =
          threshold !== undefined && amount.amountMinor > threshold
            ? 'awaiting_approval'
            : 'pending';
        const txn: WalletTransaction = {
          id: `txn-${Date.now()}`,
          kind: 'payout',
          status,
          amount,
          descriptionKey: 'txnWithdrawal',
          createdAt: this.now(),
        };
        (this.db.walletTransactions[this.currentUser.id] ??= []).push(txn);
        return txn;
      },
    );
  }
}

export class MockReferralRepository extends MockRepo {
  constructor(db: MockDatabase, behavior: MockBehavior) {
    super(db, behavior);
  }

  private currency(): string {
    return this.db.countryPacks[this.currentUser.countryCode]?.currencyCode ?? 'NGN';
  }

  async getSummary(): Promise<ReferralSummary> {
    await this.gate();
    const currency = this.currency();
    const me = this.currentUser.id;
    const code = this.codeOf(me);
    const summary = this.db.referrals[me] ?? {
      code,
      shareLink: referralShareLink(code),
      invitedCount: 0,
      activeReferrals: 0,
      earnedTotal: { amountMinor: 0, currency },
      holding: { amountMinor: 0, currency },
      available: { amountMinor: 0, currency },
    };
    const joined = Object.values(this.db.referredBy).filter((id) => id === me).length;
    return {
      ...summary,
      invitedCount: summary.invitedCount + joined,
      activeReferrals: summary.activeReferrals + joined,
      hasReferrer: me in this.db.referredBy,
    };
  }

  /** Somebody's code: the fixtures', else eight of the server's letters and digits, always the
   * same ones for one person. */
  codeOf(userId: string): string {
    const given = this.db.referrals[userId]?.code;
    if (given !== undefined) return given;
    const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    let mix = 7;
    for (const char of userId) mix = (mix * 31 + char.charCodeAt(0)) % 2147483647;
    let code = '';
    for (let i = 0; i < 8; i++) {
      mix = (mix * 31 + i) % 2147483647;
      code += alphabet[mix % alphabet.length];
    }
    return code;
  }

  /** The server's checks, in its order. */
  async claimCode(code: string, idempotencyKey: string): Promise<void> {
    await this.gate();
    const wanted = code.trim().toUpperCase();
    await this.idempotent('claimReferralCode', idempotencyKey, wanted, () => {
      const me = this.currentUser.id;
      if (referralCodeFrom(wanted) !== wanted) throw new AppError(ErrorCodes.referralCodeNotFound);
      if (me in this.db.referredBy) throw new AppError(ErrorCodes.referralAlreadyAttributed);
      const hasWorked = Object.values(this.db.requests).some(
        (r) => (r.customerId === me && r.status !== 'draft') || doesJob(r, me),
      );
      if (hasWorked) throw new AppError(ErrorCodes.referralTooLate);
      const friend = Object.keys(this.db.users).find((id) => this.codeOf(id) === wanted);
      if (friend === undefined) throw new AppError(ErrorCodes.referralCodeNotFound);
      if (friend === me) throw new AppError(ErrorCodes.referralSelf);
      this.db.referredBy[me] = friend;
    });
  }

  async requestWithdrawal(
    amount: Money,
    idempotencyKey: string,
  ): Promise<WalletTransaction> {
    await this.gate();
    return this.idempotent(
      'referralWithdrawal',
      idempotencyKey,
      `${amount.amountMinor} ${amount.currency}`,
      async () => {
        const summary = await this.getSummary();
        if (amount.amountMinor > summary.available.amountMinor) {
          throw new AppError(ErrorCodes.insufficientBalance);
        }
        return {
          id: `txn-ref-${Date.now()}`,
          kind: 'referral',
          status: 'pending',
          amount,
          descriptionKey: 'txnReferralWithdrawal',
          createdAt: this.now(),
        } satisfies WalletTransaction;
      },
    );
  }
}

export class MockPromoRepository extends MockRepo {
  async getPromos(): Promise<Promo[]> {
    await this.gate();
    return Object.values(this.db.promos);
  }

  /**
   * Redemption validity is a server decision — unknown, expired or
   * already-redeemed codes all get the single ERR_PROMO_INVALID verdict.
   */
  async redeemPromo(code: string, idempotencyKey: string): Promise<Promo> {
    await this.gate();
    const normalized = code.trim().toUpperCase();
    return this.idempotent('redeemPromo', idempotencyKey, normalized, () => {
      const promo = this.db.promos[normalized];
      if (
        !promo ||
        promo.redeemed ||
        promo.expiresAt.getTime() < this.now().getTime()
      ) {
        throw new AppError(ErrorCodes.promoInvalid);
      }
      const redeemed: Promo = { ...promo, redeemed: true };
      this.db.promos[normalized] = redeemed;
      return redeemed;
    });
  }
}

/** States in which a party can still open a dispute. */
const DISPUTABLE: ReadonlySet<JobStatus> = new Set([
  'paid_held',
  'assigned',
  'en_route',
  'arrived',
  'in_progress',
  'completed_by_provider',
  'confirmed',
]);

/** Each side's window from opening, before an officer's question extends it
 * (the server's default is configuration; this is the mock's). */
export const MOCK_EVIDENCE_WINDOW_MS = 48 * 3_600_000;

/** Photos per side per dispute, as the bucket and the RPC both enforce. */
export const MAX_DISPUTE_PHOTOS = 10;

export class MockDisputeRepository extends MockRepo {
  constructor(db: MockDatabase, behavior: MockBehavior) {
    super(db, behavior);
  }

  private roleIn(dispute: Dispute, userId: string): DisputeRole | undefined {
    const job = this.db.requests[dispute.jobId];
    if (job === undefined) return undefined;
    if (job.customerId === userId) return 'customer';
    return doesJob(job, userId) ? 'provider' : undefined;
  }

  private caseById(disputeId: string): Dispute {
    const userId = this.currentUser.id;
    const found = Object.values(this.db.disputes).find(
      (d) => d.id === disputeId && this.roleIn(d, userId) !== undefined,
    );
    // A stranger gets the same answer as a dispute that does not exist.
    if (!found) throw new AppError(ErrorCodes.disputeNotFound);
    return found;
  }

  /** The side's window: the later of the default and any question to it. */
  private dueFor(dispute: Dispute, role: DisputeRole): Date {
    let due = dispute.createdAt.getTime() + MOCK_EVIDENCE_WINDOW_MS;
    for (const { party, item } of this.db.disputeInfoRequests[dispute.id] ?? []) {
      if (party === role && item.dueAt && item.dueAt.getTime() > due) due = item.dueAt.getTime();
    }
    return new Date(due);
  }

  /** What `get_my_dispute` answers this person: their side, their own
   * evidence, a count of the other side's, and only their own amounts. A
   * worker has none: they are those of the business that sent them. */
  private view(dispute: Dispute): Dispute {
    const user = this.currentUser;
    const role = this.roleIn(dispute, user.id) ?? 'customer';
    const filed = this.db.disputeEvidence[dispute.id] ?? [];
    const mine = filed.filter((e) => e.by === user.id).map((e) => e.item);
    const active = dispute.status === 'open' || dispute.status === 'in_review';
    const due = this.dueFor(dispute, role);
    const open = active && this.now().getTime() < due.getTime();
    const paths = mine.map((e) => e.storagePath).filter((p): p is string => p !== undefined);
    const outcome = dispute.outcome;
    const job = this.db.requests[dispute.jobId];
    const sent = job !== undefined && wasGivenJob(job, user.id);
    return {
      ...dispute,
      evidencePaths: paths.length === 0 ? undefined : paths,
      myRole: role,
      openedByMe: dispute.openedBy === user.id,
      // As the server decides it: neither side of the job opened it.
      openedByStaff:
        dispute.openedBy !== undefined && this.roleIn(dispute, dispute.openedBy) === undefined,
      outcome:
        outcome === undefined
          ? undefined
          : role === 'customer'
            ? { ...outcome, providerReceived: undefined }
            : {
                ...outcome,
                serviceChargeReturned: undefined,
                customerReturned: undefined,
                ...(sent ? { providerReceived: undefined, refundOnJob: undefined } : {}),
              },
      myEvidence: mine,
      otherSideEvidenceCount: filed.length - mine.length,
      infoRequests: (this.db.disputeInfoRequests[dispute.id] ?? [])
        .filter((r) => r.party === role)
        .map((r) => r.item),
      evidenceDueAt: open ? due : undefined,
      canSubmitEvidence: open,
      canWithdraw: dispute.openedBy === user.id && dispute.status === 'open',
      photoSlotsLeft: Math.max(0, MAX_DISPUTE_PHOTOS - paths.length),
    };
  }

  async getMyDisputes(): Promise<Dispute[]> {
    await this.gate();
    const userId = this.currentUser.id;
    return Object.values(this.db.disputes)
      .filter((d) => this.roleIn(d, userId) !== undefined)
      .sort((a, b) => b.createdAt.getTime() - a.createdAt.getTime())
      .map((d) => this.view(d));
  }

  async getDispute(disputeId: string): Promise<Dispute> {
    await this.gate();
    return this.view(this.caseById(disputeId));
  }

  /** Emits the job's dispute (or undefined) immediately, then changes. */
  watchDispute(jobId: string, onChange: (dispute: Dispute | undefined) => void): Unsubscribe {
    const first = this.db.disputes[jobId];
    onChange(first === undefined ? undefined : this.view(first));
    return this.db.disputeEvents.subscribe((d) => {
      if (d.jobId === jobId) onChange(this.view(d));
    });
  }

  /**
   * Opening a dispute is an action request — the server freezes the payout,
   * starts the SLA clock and moves the job to DISPUTED. One dispute per
   * job: re-opening returns the existing one.
   */
  async openDispute(options: {
    jobId: string;
    reasonKey: string;
    idempotencyKey: string;
    details?: string;
    evidencePaths?: string[];
  }): Promise<Dispute> {
    await this.gate();
    const { jobId, reasonKey, idempotencyKey, details, evidencePaths = [] } = options;
    const opened = await this.idempotent(
      `openDispute:${jobId}`,
      idempotencyKey,
      `${reasonKey}|${details ?? ''}|${evidencePaths.join(',')}`,
      () => {
        const user = this.currentUser;
        const job = this.db.requests[jobId];
        if (!job) throw new AppError(ErrorCodes.unknown);
        if (job.customerId !== user.id && !doesJob(job, user.id)) {
          throw new AppError(ErrorCodes.permissionDenied);
        }
        const existing = this.db.disputes[jobId];
        if (existing) return existing;
        if (!DISPUTABLE.has(job.status)) {
          throw new AppError(ErrorCodes.disputeWindowClosed);
        }
        const dispute: Dispute = {
          id: `disp-${Date.now()}`,
          jobId,
          openedBy: user.id,
          reasonKey,
          status: 'open',
          createdAt: this.now(),
          details,
          slaDeadline: new Date(this.now().getTime() + 24 * 3_600_000),
        };
        this.db.disputeEvidence[dispute.id] = evidencePaths.map((path, i) => ({
          by: user.id,
          item: { id: `${dispute.id}-ev-${i}`, kind: 'photo', storagePath: path, createdAt: this.now() },
        }));
        this.store(dispute);
        const disputed: typeof job = { ...job, status: 'disputed' };
        this.db.requests[jobId] = disputed;
        this.db.jobEvents.emit(disputed);
        this.scheduleResolution(dispute.id);
        return dispute;
      },
    );
    return this.view(opened);
  }

  /** Refuses what the server refuses, in its order. */
  private openForEvidence(dispute: Dispute): DisputeRole {
    const role = this.roleIn(dispute, this.currentUser.id) ?? 'customer';
    if (dispute.status !== 'open' && dispute.status !== 'in_review') {
      throw new AppError(ErrorCodes.invalidState);
    }
    if (this.now().getTime() >= this.dueFor(dispute, role).getTime()) {
      throw new AppError(ErrorCodes.evidenceWindowClosed);
    }
    return role;
  }

  /** The mock has no storage: the bytes are dropped, the filing is kept. */
  async submitEvidencePhoto(options: {
    disputeId: string;
    clientUuid: string;
    file: Blob;
    contentType: string;
  }): Promise<void> {
    await this.gate();
    const { disputeId, clientUuid, contentType } = options;
    const extension =
      contentType === 'image/png' ? 'png' : contentType === 'image/webp' ? 'webp' : 'jpg';
    const path = `${disputeId}/${this.currentUser.id}/${clientUuid}.${extension}`;
    await this.idempotent(
      `submitDisputeEvidence:${disputeId}`,
      `dispute.evidence:${disputeId}:${clientUuid}`,
      path,
      () => {
        const dispute = this.caseById(disputeId);
        this.openForEvidence(dispute);
        const userId = this.currentUser.id;
        const filed = this.db.disputeEvidence[disputeId] ?? [];
        if (filed.some((e) => e.item.storagePath === path)) return;
        const photos = filed.filter((e) => e.by === userId && e.item.storagePath !== undefined);
        if (photos.length >= MAX_DISPUTE_PHOTOS) {
          throw new AppError(ErrorCodes.evidenceLimitReached);
        }
        this.db.disputeEvidence[disputeId] = [
          ...filed,
          {
            by: userId,
            item: { id: `ev-${clientUuid}`, kind: 'photo', storagePath: path, createdAt: this.now() },
          },
        ];
        this.db.disputeEvents.emit(dispute);
      },
    );
  }

  async submitEvidenceNote(options: {
    disputeId: string;
    note: string;
    idempotencyKey: string;
  }): Promise<void> {
    await this.gate();
    const { disputeId, note, idempotencyKey } = options;
    await this.idempotent(`submitDisputeEvidence:${disputeId}`, idempotencyKey, note, () => {
      const dispute = this.caseById(disputeId);
      this.openForEvidence(dispute);
      const trimmed = note.trim();
      if (trimmed === '') throw new AppError(ErrorCodes.invalidArgument);
      const filed = this.db.disputeEvidence[disputeId] ?? [];
      this.db.disputeEvidence[disputeId] = [
        ...filed,
        {
          by: this.currentUser.id,
          item: { id: `ev-${idempotencyKey}`, kind: 'note', note: trimmed, createdAt: this.now() },
        },
      ];
      this.db.disputeEvents.emit(dispute);
    });
  }

  /** Only the opener, only before an officer has picked it up; the job goes
   * back to where the dispute found it. */
  async withdrawDispute(options: { disputeId: string; idempotencyKey: string }): Promise<void> {
    await this.gate();
    const { disputeId, idempotencyKey } = options;
    await this.idempotent(`withdrawDispute:${disputeId}`, idempotencyKey, disputeId, () => {
      const dispute = this.caseById(disputeId);
      if (dispute.status === 'withdrawn') return;
      if (dispute.openedBy !== this.currentUser.id || dispute.status !== 'open') {
        throw new AppError(ErrorCodes.disputeNotFound);
      }
      this.store({ ...dispute, status: 'withdrawn' });
      const job = this.db.requests[dispute.jobId];
      if (job && job.status === 'disputed') {
        const restored = { ...job, status: 'confirmed' as JobStatus };
        this.db.requests[job.id] = restored;
        this.db.jobEvents.emit(restored);
      }
    });
  }

  /**
   * The mock "ops team": after `disputeResolveDelayMs` the dispute resolves
   * with half the price back and the provider found at fault, so the whole
   * service charge goes back with it (the 2026-12-18 rule) — job → REFUNDED,
   * payment → PARTIALLY_REFUNDED. All amounts are server-decided.
   */
  private scheduleResolution(disputeId: string): void {
    setTimeout(() => {
      const current = Object.values(this.db.disputes).find((d) => d.id === disputeId);
      if (!current || (current.status !== 'open' && current.status !== 'in_review')) return;
      const job = this.db.requests[current.jobId];
      const agreed = job?.agreedPrice;
      const paymentId = this.db.paymentByJob[current.jobId];
      const payment = paymentId ? this.db.payments[paymentId] : undefined;
      const currency = agreed?.currency ?? 'NGN';
      const refund: Money | undefined = agreed
        ? { amountMinor: Math.floor(agreed.amountMinor / 2), currency }
        : undefined;
      const charge = payment?.charge?.serviceCharge.amountMinor ?? 0;
      const kept = agreed && refund ? agreed.amountMinor - refund.amountMinor : 0;
      const commission = Math.floor((kept * 1250) / 10000);
      this.store({
        ...current,
        status: 'resolved',
        resolutionNoteKey: 'disputeResolvedPartialRefund',
        refundAmount: refund,
        outcome: {
          resolutionKey: 'partial_refund',
          partyReason:
            'The documents were delivered late and to the wrong desk, so half the price goes back.',
          fault: 'provider',
          resolvedAt: this.now(),
          refundOnJob: refund,
          serviceChargeReturned: { amountMinor: charge, currency },
          customerReturned: { amountMinor: (refund?.amountMinor ?? 0) + charge, currency },
          providerReceived: { amountMinor: kept - commission, currency },
        },
      });
      if (job) {
        const refunded = { ...job, status: 'refunded' as JobStatus };
        this.db.requests[job.id] = refunded;
        this.db.jobEvents.emit(refunded);
      }
      if (payment && payment.status === 'held') {
        const refunded = { ...payment, status: 'partially_refunded' as const };
        this.db.payments[payment.id] = refunded;
        this.db.paymentEvents.emit(refunded);
      }
    }, this.behavior.disputeResolveDelayMs);
  }

  private store(dispute: Dispute): void {
    this.db.disputes[dispute.jobId] = dispute;
    this.db.disputeEvents.emit(dispute);
  }
}

export class MockSupportRepository extends MockRepo {
  constructor(db: MockDatabase, behavior: MockBehavior) {
    super(db, behavior);
  }

  private sorted(): SupportTicket[] {
    return Object.values(this.db.tickets).sort(
      (a, b) => b.createdAt.getTime() - a.createdAt.getTime(),
    );
  }

  async getTickets(): Promise<SupportTicket[]> {
    await this.gate();
    return this.sorted();
  }

  /** Emits the sorted ticket list after a first look, then on every change. */
  watchTickets(onChange: (tickets: SupportTicket[]) => void): Unsubscribe {
    let active = true;
    this.getTickets().then(
      (tickets) => {
        if (active) onChange(tickets);
      },
      () => {},
    );
    const unsubscribe = this.db.supportEvents.subscribe(() => onChange(this.sorted()));
    return () => {
      active = false;
      unsubscribe();
    };
  }

  async createTicket(options: {
    subject: string;
    body: string;
    jobId?: string;
    idempotencyKey: string;
  }): Promise<SupportTicket> {
    await this.gate();
    const { subject, body, jobId, idempotencyKey } = options;
    return this.idempotent('createTicket', idempotencyKey, `${subject}|${body}|${jobId ?? ''}`, () => {
      if (subject.length < 1 || subject.length > 120 || body.length < 1 || body.length > 4000) {
        throw new AppError(ErrorCodes.invalidArgument);
      }
      const job = jobId === undefined ? undefined : this.db.requests[jobId];
      if (jobId !== undefined && !(job && isOnErrand(job, this.currentUser.id))) {
        throw new AppError(ErrorCodes.jobNotFound);
      }
      const now = this.now();
      const ticket: SupportTicket = {
        id: `ticket-${Date.now()}`,
        subject,
        jobId,
        status: 'open',
        createdAt: now,
        messages: [
          {
            id: `tmsg-${now.getTime()}`,
            body,
            fromUser: true,
            aiTriage: false,
            createdAt: now,
          },
        ],
      };
      this.db.tickets[ticket.id] = ticket;
      // Not announced, here or in a reply: on the server a page learns of what it sent from the
      // answer, and of everything else when it next looks.
      this.scheduleTriageReply(ticket.id);
      return ticket;
    });
  }

  async replyToTicket(
    ticketId: string,
    body: string,
    idempotencyKey: string,
  ): Promise<SupportTicket> {
    await this.gate();
    return this.idempotent(`replyTicket:${ticketId}`, idempotencyKey, body, () => {
      const ticket = this.db.tickets[ticketId];
      if (!ticket) throw new AppError(ErrorCodes.unknown);
      // A reply to a resolved ticket opens it again; only a closed one takes none.
      if (ticket.status === 'closed') throw new AppError(ErrorCodes.ticketClosed);
      const message = {
        id: `tmsg-${Date.now()}`,
        body,
        fromUser: true,
        aiTriage: false,
        createdAt: this.now(),
      };
      const updated: SupportTicket = {
        ...ticket,
        status: 'open',
        messages: [...ticket.messages, message],
      };
      this.db.tickets[ticketId] = updated;
      this.scheduleTriageReply(ticketId);
      return updated;
    });
  }

  /** AI first-line triage replies after a delay (human handoff is server-side). */
  private scheduleTriageReply(ticketId: string): void {
    setTimeout(() => {
      const ticket = this.db.tickets[ticketId];
      if (!ticket || ticket.status !== 'open') return;
      const reply = {
        id: `tmsg-ai-${Date.now()}`,
        body:
          'Thanks for the details. I have logged this and flagged it for ' +
          'our support team. You will hear from a human agent shortly.',
        fromUser: false,
        aiTriage: true,
        createdAt: this.now(),
      };
      const updated: SupportTicket = {
        ...ticket,
        status: 'awaiting_user',
        messages: [...ticket.messages, reply],
      };
      this.db.tickets[ticketId] = updated;
      this.db.supportEvents.emit(updated);
    }, this.behavior.supportTriageDelayMs);
  }
}

const MAX_TRUSTED_CONTACTS = 5;
const ACCOUNT_DELETION_GRACE_MS = 30 * 86_400_000;

export class MockSettingsRepository extends MockRepo {
  constructor(db: MockDatabase, behavior: MockBehavior) {
    super(db, behavior);
  }

  private defaultPrefs(): NotificationPreferences {
    return { push: true, sms: false, email: false, marketing: false };
  }

  async getNotificationPreferences(): Promise<NotificationPreferences> {
    await this.gate();
    return this.db.notificationPrefs[this.currentUser.id] ?? this.defaultPrefs();
  }

  async updateNotificationPreferences(
    preferences: NotificationPreferences,
    idempotencyKey: string,
  ): Promise<NotificationPreferences> {
    await this.gate();
    return this.idempotent(
      'updateNotificationPreferences',
      idempotencyKey,
      JSON.stringify(preferences),
      () => {
        this.db.notificationPrefs[this.currentUser.id] = preferences;
        return preferences;
      },
    );
  }

  async getTrustedContacts(): Promise<TrustedContact[]> {
    await this.gate();
    return [...(this.db.trustedContacts[this.currentUser.id] ?? [])];
  }

  /** As `add_trusted_contact`: a number in E.164, and up to 5 contacts. */
  async addTrustedContact(options: {
    name: string;
    phoneE164: string;
    idempotencyKey: string;
  }): Promise<TrustedContact> {
    await this.gate();
    const { name, phoneE164, idempotencyKey } = options;
    return this.idempotent(
      'addTrustedContact',
      idempotencyKey,
      `${name}|${phoneE164}`,
      () => {
        if (!/^\+[1-9][0-9]{6,14}$/.test(phoneE164)) throw new AppError(ErrorCodes.invalidArgument);
        const list = (this.db.trustedContacts[this.currentUser.id] ??= []);
        if (list.length >= MAX_TRUSTED_CONTACTS) {
          throw new AppError(ErrorCodes.trustedContactLimit);
        }
        const contact: TrustedContact = {
          id: `tc-${Date.now()}`,
          name,
          phoneE164,
        };
        list.push(contact);
        return contact;
      },
    );
  }

  async removeTrustedContact(contactId: string, idempotencyKey: string): Promise<void> {
    await this.gate();
    return this.idempotent(`removeTrustedContact:${contactId}`, idempotencyKey, '', () => {
      const userId = this.currentUser.id;
      this.db.trustedContacts[userId] = (this.db.trustedContacts[userId] ?? []).filter(
        (c) => c.id !== contactId,
      );
    });
  }

  /**
   * In-app account deletion with a grace period (spec: store_readiness).
   * Returns the scheduled deletion date; signing back in before it cancels.
   */
  async requestAccountDeletion(idempotencyKey: string): Promise<Date> {
    await this.gate();
    return this.idempotent('requestAccountDeletion', idempotencyKey, '', () => {
      const when = new Date(this.now().getTime() + ACCOUNT_DELETION_GRACE_MS);
      this.db.accountDeletions[this.currentUser.id] = when;
      return when;
    });
  }

  /** Keeps an account scheduled for erasure; false when nothing was scheduled. */
  async cancelAccountDeletion(idempotencyKey: string): Promise<boolean> {
    await this.gate();
    return this.idempotent('cancelAccountDeletion', idempotencyKey, '', () => {
      const scheduled = this.currentUser.id in this.db.accountDeletions;
      delete this.db.accountDeletions[this.currentUser.id];
      return scheduled;
    });
  }

  /** GDPR-style data export. Returns an opaque export reference. */
  async requestDataExport(idempotencyKey: string): Promise<string> {
    await this.gate();
    return this.idempotent('requestDataExport', idempotencyKey, '', () => {
      return `export-${this.currentUser.id}-${Date.now()}`;
    });
  }
}
