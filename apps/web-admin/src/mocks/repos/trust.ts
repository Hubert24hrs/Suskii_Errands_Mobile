// Trust & safety repositories: disputes (server-computed resolution quotes),
// support tickets, the SOS operations console (live trail ticker), and
// risk/fraud cases.

import { roundHalfEven } from '../behavior';
import { AppError, ErrorCodes } from '../errors';
import type {
  DisputeCase,
  DisputeCaseFacts,
  DisputeCaseStatus,
  DisputeEvidenceItem,
  DisputeFault,
  DisputePartyHistory,
  DisputeProofPhoto,
  DisputeResolutionAction,
  DisputeResolutionQuote,
  Money,
  RiskCase,
  SosAlertAdmin,
  SupportTicketAdmin,
} from '../types';
import { MockRepo, type Unsubscribe } from './base';

/** What each action refunds, in basis points of the job's part: what the real repo asks for. */
function refundBps(action: DisputeResolutionAction, partialPercent?: number): number {
  switch (action) {
    case 'refund_full':
      return 10_000;
    case 'refund_partial': {
      const pct = partialPercent ?? 50;
      if (!Number.isInteger(pct) || pct <= 0 || pct >= 100) {
        throw new AppError(ErrorCodes.invalidState);
      }
      return pct * 100;
    }
    case 'release_to_provider':
    case 'reject':
      return 0;
  }
}

/** `private.proportional_share`: `part` of `whole` applied to `amount`, exact at both ends. */
function proportionalShare(amount: number, part: number, whole: number): number {
  if (amount <= 0 || part <= 0 || whole <= 0) return 0;
  if (part >= whole) return amount;
  return roundHalfEven(amount * part, whole);
}

export class MockDisputeRepository extends MockRepo {
  async listDisputes(status?: DisputeCaseStatus): Promise<DisputeCase[]> {
    await this.gate();
    this.requirePermission('disputes.read');
    return Object.values(this.db.disputes).filter((d) => !status || d.status === status);
  }

  async getDispute(disputeId: string): Promise<DisputeCase> {
    await this.gate();
    this.requirePermission('disputes.read');
    const dispute = this.db.disputes[disputeId];
    if (!dispute) throw new AppError(ErrorCodes.unknown);
    return dispute;
  }

  /** Take ownership of a dispute (open → in_review, assigned to self). */
  async assignDispute(disputeId: string, idempotencyKey: string): Promise<DisputeCase> {
    await this.gate();
    const admin = this.requirePermission('disputes.resolve');
    return this.idempotent(`disputes.assign:${disputeId}`, idempotencyKey, '', () => {
      const dispute = this.db.disputes[disputeId];
      if (!dispute) throw new AppError(ErrorCodes.unknown);
      if (dispute.status !== 'open') throw new AppError(ErrorCodes.invalidState);
      dispute.status = 'in_review';
      dispute.assignedToAdminId = admin.id;
      this.audit('disputes.assign', `dispute/${disputeId}`);
      return dispute;
    });
  }

  /**
   * Server-computed resolution quote: the admin chooses an action (and, for
   * refund_partial, a percentage) — the exact amounts come back from the
   * server, never derived client-side.
   */
  async getResolutionQuote(
    disputeId: string,
    action: DisputeResolutionAction,
    partialPercent?: number,
    fault?: DisputeFault,
  ): Promise<DisputeResolutionQuote> {
    await this.gate();
    this.requirePermission('disputes.read');
    const dispute = this.db.disputes[disputeId];
    if (!dispute) throw new AppError(ErrorCodes.unknown);
    return this.computeResolutionQuote(dispute, action, partialPercent, fault);
  }

  /** The mock has no storage: files come back without a link, and the screen says so. */
  async getEvidence(disputeId: string): Promise<DisputeEvidenceItem[]> {
    await this.gate();
    this.requirePermission('disputes.resolve');
    const dispute = this.db.disputes[disputeId];
    if (!dispute) throw new AppError(ErrorCodes.unknown);
    return dispute.evidence.map((e) => ({
      id: e.id,
      party: e.uploadedBy === 'system' ? 'staff' : e.uploadedBy,
      kind: e.kind === 'chat_excerpt' ? 'message_range' : e.kind === 'location_log' ? 'location_range' : e.kind === 'payment_record' ? 'receipt' : e.kind,
      note: e.label,
      createdAt: e.uploadedAt,
    }));
  }

  async getProofPhotos(jobId: string): Promise<DisputeProofPhoto[]> {
    await this.gate();
    this.requirePermission('disputes.read');
    return this.db.jobs[jobId] ? [{ id: `proof-${jobId}`, kind: 'delivery', capturedAt: this.now() }] : [];
  }

  async getCaseFacts(disputeId: string): Promise<DisputeCaseFacts> {
    await this.gate();
    this.requirePermission('disputes.resolve');
    const dispute = this.db.disputes[disputeId];
    if (!dispute) throw new AppError(ErrorCodes.unknown);
    const terms = this.db.disputeMoneyTerms[disputeId];
    return {
      sections: {
        job: {
          status: 'disputed',
          frozen_from: 'completed_by_provider',
          agreed_amount_minor: dispute.heldAmount.amountMinor,
          service_charge_minor: terms?.serviceChargeMinor ?? 0,
          currency: dispute.heldAmount.currency,
          delivery_pin_required: true,
          delivery_pin_verified_at: null,
        },
        chat: { customer_messages: 6, provider_messages: 4 },
        calls: { count: 1, answered: 1, total_seconds: 74 },
        trail: { samples: 212, mock_location_samples: 0, closest_m_to_dropoff: 18 },
      },
      infoRequests: (this.db.disputeInfoRequests[disputeId] ?? []).slice(),
      staffNotes: (this.db.disputeStaffNotes[disputeId] ?? []).slice(),
    };
  }

  async getPartyHistory(disputeId: string): Promise<DisputePartyHistory> {
    await this.gate();
    this.requirePermission('disputes.resolve');
    const dispute = this.db.disputes[disputeId];
    if (!dispute) throw new AppError(ErrorCodes.unknown);
    const currency = dispute.heldAmount.currency;
    return {
      customer: { jobsCompleted: 14, disputesOpened: 1, disputesAgainst: 0, disputesOpenedByStaff: 0, faultsFound: 0, refundsTotal: { amountMinor: 0, currency }, outcomes: { released_to_provider: 1 } },
      provider: { jobsCompleted: 87, disputesOpened: 0, disputesAgainst: 2, disputesOpenedByStaff: 0, faultsFound: 1, refundsTotal: { amountMinor: 250_000, currency }, outcomes: { partial_refund: 1, dispute_rejected: 1 } },
    };
  }

  async requestInfo(
    disputeId: string,
    party: 'customer' | 'provider',
    message: string,
    idempotencyKey: string,
  ): Promise<void> {
    await this.gate();
    this.requirePermission('disputes.resolve');
    const text = message.trim();
    if (text === '') throw new AppError('ERR_INVALID_ARGUMENT');
    await this.idempotent(`disputes.request_info:${disputeId}`, idempotencyKey, `${party}:${text}`, () => {
      const dispute = this.db.disputes[disputeId];
      if (!dispute) throw new AppError(ErrorCodes.unknown);
      if (dispute.status !== 'open' && dispute.status !== 'in_review') {
        throw new AppError(ErrorCodes.invalidState);
      }
      const due = new Date(this.now().getTime() + 24 * 3_600_000);
      // Asking reopens that side for a day, as the server does.
      if (party === 'customer') dispute.customerEvidenceDueAt = due;
      else dispute.providerEvidenceDueAt = due;
      this.db.disputeInfoRequests[disputeId] = [
        ...(this.db.disputeInfoRequests[disputeId] ?? []),
        { id: `dir-${idempotencyKey}`, party, message: text, dueAt: due, createdAt: this.now() },
      ];
      this.audit('disputes.request_info', `dispute/${disputeId}`, party);
    });
  }

  /**
   * Resolve a dispute. Sensitive (reauth within 5 min) and restricted to
   * dispute officers / super admins. Applies the server-computed amounts to
   * the job and writes the resolution onto the case.
   */
  async resolveDispute(
    disputeId: string,
    action: DisputeResolutionAction,
    options: { partialPercent?: number; note?: string; partyReason?: string; fault?: DisputeFault },
    idempotencyKey: string,
  ): Promise<DisputeCase> {
    await this.gate();
    const admin = this.requireSensitive('disputes.resolve');
    const note = options.note?.trim() ?? '';
    // The staff note is required, as resolve_dispute requires it.
    if (note === '') throw new AppError('ERR_INVALID_ARGUMENT');
    return this.idempotent(
      `disputes.resolve:${disputeId}`,
      idempotencyKey,
      `${action}:${options.partialPercent ?? ''}:${options.fault ?? ''}`,
      () => {
        const dispute = this.db.disputes[disputeId];
        if (!dispute) throw new AppError(ErrorCodes.unknown);
        if (dispute.status !== 'open' && dispute.status !== 'in_review') {
          throw new AppError(ErrorCodes.alreadyReviewed);
        }
        const quote = this.computeResolutionQuote(
          dispute,
          action,
          options.partialPercent,
          options.fault,
        );
        this.db.disputeStaffNotes[disputeId] = [
          ...(this.db.disputeStaffNotes[disputeId] ?? []),
          { kind: 'resolution', note, authorId: admin.id, createdAt: this.now() },
        ];
        dispute.status = action === 'reject' ? 'rejected' : 'resolved';
        // The case records the decision in the job's terms; the refund it creates is what the
        // customer gets back, service charge share included.
        dispute.resolution = {
          action,
          jobRefund: quote.jobRefund,
          customerRefund:
            quote.customerRefund.amountMinor > 0
              ? { amount: quote.customerRefund, status: 'pending' }
              : undefined,
          fault: options.fault,
          partyReason: options.partyReason?.trim() || undefined,
          byAdminId: admin.id,
          at: this.now(),
        };
        const job = this.db.jobs[dispute.jobId];
        if (job) {
          job.status =
            action === 'refund_full' || action === 'refund_partial'
              ? 'refunded'
              : 'confirmed';
        }
        this.audit(
          `disputes.resolve_${action}`,
          `dispute/${disputeId}`,
          options.note ??
            `job refund ${quote.jobRefund.amountMinor}, customer refund ${quote.customerRefund.amountMinor}, release ${quote.releaseToProvider.amountMinor} ${quote.jobRefund.currency}`,
        );
        return dispute;
      },
    );
  }

  /**
   * dispute_resolution_quote's arithmetic. The decision is a share of the job's part (the price
   * less any promo). The service charge follows fault (the 2026-12-18 rule): provider or
   * platform at fault, all of it goes back; customer or nobody, none; no fault given, all of it
   * when anything is refunded. The platform funds the promo on what is kept, and takes its
   * commission from what is kept.
   */
  private computeResolutionQuote(
    dispute: DisputeCase,
    action: DisputeResolutionAction,
    partialPercent?: number,
    fault?: DisputeFault,
  ): DisputeResolutionQuote {
    const terms = this.db.disputeMoneyTerms[dispute.id];
    if (!terms) throw new AppError(ErrorCodes.unknown);
    const currency = dispute.heldAmount.currency;
    const m = (amountMinor: number): Money => ({ amountMinor, currency });
    const held = dispute.heldAmount.amountMinor;
    const refund = roundHalfEven(held * refundBps(action, partialPercent), 10_000);
    const serviceChargeRefund =
      fault === 'customer' || fault === 'none'
        ? 0
        : fault === 'provider' || fault === 'platform' || refund > 0
          ? terms.serviceChargeMinor
          : 0;
    const promo =
      refund === 0 ? terms.discountMinor : proportionalShare(terms.discountMinor, held - refund, held);
    const kept = held - refund + promo;
    const commission = roundHalfEven(kept * terms.commissionBps, 10_000);
    const fee = terms.providerGatewayFeeMinor;
    return {
      action,
      heldForJob: m(held),
      jobRefund: m(refund),
      serviceChargeRefund: m(serviceChargeRefund),
      customerRefund: m(refund + serviceChargeRefund),
      releaseToProvider: m(kept - commission - fee),
      commission: m(commission),
      serviceChargeKept: m(terms.serviceChargeMinor - serviceChargeRefund),
      promoFunded: m(promo),
      providerGatewayFee: m(fee),
    };
  }
}

export class MockSupportRepository extends MockRepo {
  async listTickets(status?: SupportTicketAdmin['status']): Promise<SupportTicketAdmin[]> {
    await this.gate();
    this.requirePermission('support.read');
    return Object.values(this.db.tickets).filter((t) => !status || t.status === status);
  }

  async getTicket(ticketId: string): Promise<SupportTicketAdmin> {
    await this.gate();
    this.requirePermission('support.read');
    const ticket = this.db.tickets[ticketId];
    if (!ticket) throw new AppError(ErrorCodes.unknown);
    return ticket;
  }

  async assignTicket(ticketId: string, idempotencyKey: string): Promise<SupportTicketAdmin> {
    await this.gate();
    const admin = this.requirePermission('support.manage');
    return this.idempotent(`support.assign:${ticketId}`, idempotencyKey, '', () => {
      const ticket = this.db.tickets[ticketId];
      if (!ticket) throw new AppError(ErrorCodes.unknown);
      if (ticket.status === 'closed') throw new AppError(ErrorCodes.invalidState);
      ticket.status = 'assigned';
      ticket.assignedToAdminId = admin.id;
      this.audit('support.assign', `ticket/${ticketId}`);
      return ticket;
    });
  }

  async replyTicket(
    ticketId: string,
    body: string,
    idempotencyKey: string,
  ): Promise<SupportTicketAdmin> {
    await this.gate();
    this.requirePermission('support.manage');
    return this.idempotent(`support.reply:${ticketId}`, idempotencyKey, body, () => {
      const ticket = this.db.tickets[ticketId];
      if (!ticket) throw new AppError(ErrorCodes.unknown);
      if (ticket.status === 'closed') throw new AppError(ErrorCodes.invalidState);
      ticket.messages.push({
        id: `stm-${ticket.messages.length + 1}-${Date.now()}`,
        author: 'agent',
        body,
        at: this.now(),
      });
      this.audit('support.reply', `ticket/${ticketId}`);
      return ticket;
    });
  }

  async closeTicket(ticketId: string, idempotencyKey: string): Promise<SupportTicketAdmin> {
    await this.gate();
    this.requirePermission('support.manage');
    return this.idempotent(`support.close:${ticketId}`, idempotencyKey, '', () => {
      const ticket = this.db.tickets[ticketId];
      if (!ticket) throw new AppError(ErrorCodes.unknown);
      if (ticket.status === 'closed') throw new AppError(ErrorCodes.invalidState);
      ticket.status = 'closed';
      this.audit('support.close', `ticket/${ticketId}`);
      return ticket;
    });
  }
}

export class MockSosRepository extends MockRepo {
  private ticker: ReturnType<typeof setInterval> | null = null;
  private watcherCount = 0;

  async listAlerts(status?: SosAlertAdmin['status']): Promise<SosAlertAdmin[]> {
    await this.gate();
    this.requirePermission('sos.read');
    return Object.values(this.db.sosAlerts).filter((a) => !status || a.status === status);
  }

  async getAlert(alertId: string): Promise<SosAlertAdmin> {
    await this.gate();
    this.requirePermission('sos.read');
    const alert = this.db.sosAlerts[alertId];
    if (!alert) throw new AppError(ErrorCodes.unknown);
    return alert;
  }

  /**
   * Real-time operations feed: emits every SOS alert update. While at least
   * one watcher is attached, active alerts keep accruing location pings
   * (every mockBehavior.sosTickIntervalMs) — the console map trails live.
   */
  watchAlerts(listener: (alert: SosAlertAdmin) => void): Unsubscribe {
    this.requirePermission('sos.read');
    this.startTicker();
    const unsubscribe = this.db.sosEvents.subscribe(listener);
    return () => {
      unsubscribe();
      this.stopTicker();
    };
  }

  async acknowledge(alertId: string, idempotencyKey: string): Promise<SosAlertAdmin> {
    await this.gate();
    const admin = this.requirePermission('sos.manage');
    return this.idempotent(`sos.acknowledge:${alertId}`, idempotencyKey, '', () => {
      const alert = this.db.sosAlerts[alertId];
      if (!alert) throw new AppError(ErrorCodes.unknown);
      if (alert.status !== 'active') throw new AppError(ErrorCodes.invalidState);
      alert.status = 'acknowledged';
      alert.acknowledgedByAdminId = admin.id;
      alert.acknowledgedAt = this.now();
      this.audit('sos.acknowledge', `sos/${alertId}`);
      this.db.sosEvents.emit(alert);
      return alert;
    });
  }

  async resolve(
    alertId: string,
    note: string,
    idempotencyKey: string,
  ): Promise<SosAlertAdmin> {
    await this.gate();
    this.requirePermission('sos.manage');
    return this.idempotent(`sos.resolve:${alertId}`, idempotencyKey, note, () => {
      const alert = this.db.sosAlerts[alertId];
      if (!alert) throw new AppError(ErrorCodes.unknown);
      if (alert.status === 'resolved') throw new AppError(ErrorCodes.invalidState);
      alert.status = 'resolved';
      alert.resolvedAt = this.now();
      alert.resolutionNote = note;
      this.audit('sos.resolve', `sos/${alertId}`, note);
      this.db.sosEvents.emit(alert);
      return alert;
    });
  }

  private startTicker(): void {
    this.watcherCount++;
    if (this.ticker) return;
    this.ticker = setInterval(() => {
      for (const alert of Object.values(this.db.sosAlerts)) {
        if (alert.status !== 'active') continue;
        const last = alert.trail[alert.trail.length - 1];
        // Small deterministic drift north-west so the trail visibly moves.
        alert.trail.push({
          at: this.now(),
          point: {
            latitude: last.point.latitude + 0.0007,
            longitude: last.point.longitude - 0.0009,
          },
        });
        const job = this.db.jobs[alert.jobId];
        if (job?.livePosition) job.livePosition = alert.trail[alert.trail.length - 1].point;
        this.db.sosEvents.emit(alert);
      }
    }, this.behavior.sosTickIntervalMs);
    // Never keep a Node process alive just for the mock ticker.
    if (typeof this.ticker === 'object' && 'unref' in this.ticker) this.ticker.unref();
  }

  private stopTicker(): void {
    this.watcherCount = Math.max(0, this.watcherCount - 1);
    if (this.watcherCount === 0 && this.ticker) {
      clearInterval(this.ticker);
      this.ticker = null;
    }
  }
}

export class MockRiskRepository extends MockRepo {
  async listCases(status?: RiskCase['status']): Promise<RiskCase[]> {
    await this.gate();
    this.requirePermission('risk.read');
    return Object.values(this.db.riskCases).filter((c) => !status || c.status === status);
  }

  async getCase(caseId: string): Promise<RiskCase> {
    await this.gate();
    this.requirePermission('risk.read');
    const riskCase = this.db.riskCases[caseId];
    if (!riskCase) throw new AppError(ErrorCodes.unknown);
    return riskCase;
  }

  async markReviewed(caseId: string, idempotencyKey: string): Promise<RiskCase> {
    await this.gate();
    const admin = this.requirePermission('risk.review');
    return this.idempotent(`risk.review:${caseId}`, idempotencyKey, '', () => {
      const riskCase = this.db.riskCases[caseId];
      if (!riskCase) throw new AppError(ErrorCodes.unknown);
      if (riskCase.status !== 'open') throw new AppError(ErrorCodes.alreadyReviewed);
      riskCase.status = 'reviewed';
      riskCase.reviewedByAdminId = admin.id;
      this.audit('risk.mark_reviewed', `risk/${caseId}`);
      return riskCase;
    });
  }

  async escalate(caseId: string, idempotencyKey: string): Promise<RiskCase> {
    await this.gate();
    const admin = this.requirePermission('risk.review');
    return this.idempotent(`risk.escalate:${caseId}`, idempotencyKey, '', () => {
      const riskCase = this.db.riskCases[caseId];
      if (!riskCase) throw new AppError(ErrorCodes.unknown);
      if (riskCase.status === 'escalated') throw new AppError(ErrorCodes.invalidState);
      riskCase.status = 'escalated';
      riskCase.reviewedByAdminId = admin.id;
      this.audit('risk.escalate', `risk/${caseId}`);
      return riskCase;
    });
  }
}
