// Trust and safety over the backend's queues: disputes (resolved by
// resolve_dispute with a refund the server quotes), support tickets, the SOS
// queue (sos_incidents, with the ops:sos broadcast topic as its live feed) and
// the fraud-flag review queue.

import { AppError, ErrorCodes } from '@/mocks/errors';
import type { Unsubscribe } from '@/mocks/repositories';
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
  FeedState,
  RiskCase,
  RiskCaseKind,
  SosAlertAdmin,
  SosEmergencyNumber,
  SupportTicketAdmin,
} from '@/mocks/types';

import { SupabaseAdminRepo, money } from './base';
import { mapDisputeResolutionQuote, mapPartyHistory, pickResolutionRefund } from './financeMappers';
import { SupabaseGateway, type Row } from './gateway';
import { geoPointFromWire } from './geo';
import { emergencyNumbersFromConfig, sosStatusFromWire } from './sosMappers';
import { isOpenSos, sosActions } from '../sos';
import { sortTickets, ticketStatusFromWire } from '../supportTickets';

// ---------------------------------------------------------------------------
// Disputes
//
// A decision is made in the job's terms and the customer is refunded in theirs (ADR-0040):
// resolve_dispute takes the refund on the job's part of the payment, and returns the same
// share of the customer's service charge with it. The quote carries both figures, and so
// does a resolved case: `disputes.refund_minor` is the decision, the refund row is what the
// customer gets back.
// ---------------------------------------------------------------------------

const DISPUTE_STATUS: Record<string, DisputeCaseStatus> = {
  open: 'open',
  under_review: 'in_review',
  resolved: 'resolved',
  withdrawn: 'withdrawn',
};

/** What each console action asks the server to refund, in basis points of the job. */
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

/** resolve_dispute's resolution keys: lowercase, digits and underscore. */
const RESOLUTION_KEY: Record<DisputeResolutionAction, string> = {
  refund_full: 'full_refund',
  refund_partial: 'partial_refund',
  release_to_provider: 'released_to_provider',
  reject: 'dispute_rejected',
};

const DISPUTE_COLUMNS =
  'id, request_id, opened_by, reason_code, description, status, assigned_officer_id, sla_due_at, customer_evidence_due_at, provider_evidence_due_at, resolution_key, resolution_note, fault, refund_minor, resolved_at, created_at';

/** Long enough to look through a case, short enough that a copied link soon stops working. */
const SIGNED_URL_TTL_SECONDS = 600;

const FAULTS: readonly DisputeFault[] = ['customer', 'provider', 'platform', 'none'];

function faultOf(value: unknown): DisputeFault | undefined {
  return FAULTS.find((f) => f === value);
}

function timestampOrUndefined(value: unknown): Date | undefined {
  return value == null ? undefined : SupabaseGateway.asTimestamp(value);
}

function objectOf(value: unknown): Row {
  return value !== null && typeof value === 'object' && !Array.isArray(value) ? (value as Row) : {};
}

function rowsOf(value: unknown): Row[] {
  return Array.isArray(value)
    ? value.filter((v): v is Row => v !== null && typeof v === 'object')
    : [];
}

export class SupabaseDisputeRepository extends SupabaseAdminRepo {
  async listDisputes(status?: DisputeCaseStatus): Promise<DisputeCase[]> {
    const rows = await this.gw.selectList(
      'disputes',
      DISPUTE_COLUMNS,
      { orderBy: 'created_at', ascending: false, limit: 200 },
    );
    const cases = await this.cases(rows, false);
    return cases.filter((c) => !status || c.status === status);
  }

  async getDispute(disputeId: string): Promise<DisputeCase> {
    const row = await this.gw.selectSingle(
      'disputes',
      DISPUTE_COLUMNS,
      'id',
      disputeId,
    );
    if (!row) throw new AppError(ErrorCodes.notFound);
    return (await this.cases([row], true))[0]!;
  }

  /** Takes the case: under_review and assigned to the caller. */
  async assignDispute(disputeId: string, idempotencyKey: string): Promise<DisputeCase> {
    await this.gw.rpc('assign_dispute', {
      p_idempotency_key: idempotencyKey,
      p_dispute_id: disputeId,
      p_officer_id: await this.selfId(),
    });
    return this.getDispute(disputeId);
  }

  /** The fault goes to the quote as to the decision: it sets how much service charge goes
   * back (provider or platform at fault, all of it; customer or nobody, none). */
  async getResolutionQuote(
    disputeId: string,
    action: DisputeResolutionAction,
    partialPercent?: number,
    fault?: DisputeFault,
  ): Promise<DisputeResolutionQuote> {
    const row = SupabaseAdminRepo.first(
      await this.gw.rpcRows('dispute_resolution_quote', {
        p_dispute_id: disputeId,
        p_refund_bps: refundBps(action, partialPercent),
        p_fault: fault,
      }),
    );
    return mapDisputeResolutionQuote(row, action);
  }

  /**
   * Resolves with exactly the refund the server quoted. A written reason is required:
   * resolve_dispute refuses one without, because the parties are owed an explanation.
   */
  async resolveDispute(
    disputeId: string,
    action: DisputeResolutionAction,
    options: { partialPercent?: number; note?: string; partyReason?: string; fault?: DisputeFault },
    idempotencyKey: string,
  ): Promise<DisputeCase> {
    await this.requireRecentMfa('disputes.resolve');
    const note = options.note?.trim() ?? '';
    if (note === '') throw new AppError('ERR_INVALID_ARGUMENT');
    const partyReason = options.partyReason?.trim() ?? '';
    const quote = await this.getResolutionQuote(
      disputeId,
      action,
      options.partialPercent,
      options.fault,
    );
    await this.gw.rpc('resolve_dispute', {
      p_idempotency_key: idempotencyKey,
      p_dispute_id: disputeId,
      p_resolution_key: RESOLUTION_KEY[action],
      // The job's terms, never the customer's refund: the server adds the service charge's
      // share itself, so passing customerRefund would return that share twice.
      p_refund_minor: quote.jobRefund.amountMinor,
      // Staff only.
      p_note: note,
      p_fault: options.fault,
      // What both sides read; without it they see a stock sentence for the outcome.
      p_party_reason: partyReason === '' ? undefined : partyReason,
    });
    return this.getDispute(disputeId);
  }

  /** Both sides' evidence and staff's, each file signed from the bucket it lives in. */
  async getEvidence(disputeId: string): Promise<DisputeEvidenceItem[]> {
    const rows = await this.gw.rpcRows('dispute_evidence_list', { p_dispute_id: disputeId });
    const byBucket = new Map<string, string[]>();
    for (const row of rows) {
      const bucket = row['bucket'];
      const path = row['storage_path'];
      if (typeof bucket === 'string' && typeof path === 'string') {
        byBucket.set(bucket, [...(byBucket.get(bucket) ?? []), path]);
      }
    }
    const signed = new Map<string, string | null>();
    for (const [bucket, paths] of byBucket) {
      const urls = await this.gw.signedUrls(bucket, paths, SIGNED_URL_TTL_SECONDS);
      for (const [path, url] of urls) signed.set(`${bucket}/${path}`, url);
    }
    return rows.map((row) => {
      const party = String(row['party']);
      const bucket = row['bucket'];
      const path = row['storage_path'];
      return {
        id: String(row['id']),
        party: party === 'customer' || party === 'provider' ? party : 'staff',
        kind: String(row['kind']),
        note: row['note'] == null ? undefined : String(row['note']),
        createdAt: SupabaseGateway.asTimestamp(row['created_at']),
        url:
          typeof bucket === 'string' && typeof path === 'string'
            ? (signed.get(`${bucket}/${path}`) ?? undefined)
            : undefined,
      };
    });
  }

  /** The provider's own photos from the job, signed for a short while. */
  async getProofPhotos(jobId: string): Promise<DisputeProofPhoto[]> {
    const rows = await this.gw.selectList(
      'proofs',
      'id, kind, storage_path, device_captured_at',
      { column: 'request_id', value: jobId, orderBy: 'device_captured_at' },
    );
    const paths = rows
      .map((r) => r['storage_path'])
      .filter((p): p is string => typeof p === 'string');
    const signed = await this.gw.signedUrls('job-proofs', paths, SIGNED_URL_TTL_SECONDS);
    return rows.map((r) => ({
      id: String(r['id']),
      kind: String(r['kind']),
      capturedAt: timestampOrUndefined(r['device_captured_at']),
      url:
        typeof r['storage_path'] === 'string'
          ? (signed.get(r['storage_path']) ?? undefined)
          : undefined,
    }));
  }

  async getCaseFacts(disputeId: string): Promise<DisputeCaseFacts> {
    const facts = objectOf(await this.gw.rpc('dispute_case_facts', { p_dispute_id: disputeId }));
    const sections: DisputeCaseFacts['sections'] = {};
    for (const [key, value] of Object.entries(facts)) {
      if (key === 'info_requests' || key === 'staff_notes') continue;
      if (Array.isArray(value)) sections[key] = value;
      else if (value !== null && typeof value === 'object') sections[key] = value as Row;
    }
    return {
      sections,
      infoRequests: rowsOf(facts['info_requests']).map((r) => ({
        id: String(r['id']),
        party: r['party'] === 'provider' ? 'provider' : 'customer',
        message: String(r['message'] ?? ''),
        dueAt: timestampOrUndefined(r['due_at']),
        createdAt: SupabaseGateway.asTimestamp(r['created_at']),
      })),
      staffNotes: rowsOf(facts['staff_notes']).map((r) => ({
        kind: String(r['kind'] ?? 'note'),
        note: String(r['note'] ?? ''),
        authorId: r['author_id'] == null ? undefined : String(r['author_id']),
        createdAt: SupabaseGateway.asTimestamp(r['created_at']),
      })),
    };
  }

  async getPartyHistory(disputeId: string): Promise<DisputePartyHistory> {
    return mapPartyHistory(await this.gw.rpc('dispute_party_history', { p_dispute_id: disputeId }));
  }

  /** Asks one side for more; the server reopens that side's evidence window. */
  async requestInfo(
    disputeId: string,
    party: 'customer' | 'provider',
    message: string,
    idempotencyKey: string,
  ): Promise<void> {
    const text = message.trim();
    if (text === '') throw new AppError('ERR_INVALID_ARGUMENT');
    await this.gw.rpc('request_dispute_info', {
      p_idempotency_key: idempotencyKey,
      p_dispute_id: disputeId,
      p_party: party,
      p_message: text,
    });
  }

  private async cases(rows: Row[], detail: boolean): Promise<DisputeCase[]> {
    const requestIds = rows.map((r) => r['request_id']);
    const [requests, jobs, payments] = await Promise.all([
      this.gw.selectList('requests', 'id, customer_id, country_code', {
        inColumn: 'id',
        inValues: requestIds,
      }),
      this.gw.selectList('jobs', 'request_id, provider_id, agreed_amount_minor, currency', {
        inColumn: 'request_id',
        inValues: requestIds,
      }),
      this.gw.selectList('payments', 'request_id, kind, job_amount_minor, currency, status', {
        inColumn: 'request_id',
        inValues: requestIds,
      }),
    ]);
    const requestOf = new Map(requests.map((r) => [String(r['id']), r]));
    const jobOf = new Map(jobs.map((j) => [String(j['request_id']), j]));
    // The opener (customer, provider or support) is named whether or not the request itself is in
    // the caller's scope.
    const names = await this.names([
      ...rows.map((r) => r['opened_by']),
      ...requests.map((r) => r['customer_id']),
      ...jobs.map((j) => j['provider_id']),
    ]);
    const refunds = detail
      ? await this.gw.selectList(
          'refunds',
          'request_id, amount_minor, currency, reason_code, status, created_at',
          { inColumn: 'request_id', inValues: requestIds },
        )
      : [];

    return rows.map((row): DisputeCase => {
      const requestId = String(row['request_id']);
      const request = requestOf.get(requestId);
      const job = jobOf.get(requestId);
      const payment = payments.find(
        (p) => String(p['request_id']) === requestId && p['kind'] === 'job',
      );
      const customerId = String(request?.['customer_id'] ?? row['opened_by']);
      const providerId = String(job?.['provider_id'] ?? '');
      const currency = payment?.['currency'] ?? job?.['currency'] ?? '';
      const resolutionKey = row['resolution_key'] ? String(row['resolution_key']) : undefined;
      const action = (Object.entries(RESOLUTION_KEY).find(([, key]) => key === resolutionKey)?.[0] ??
        undefined) as DisputeResolutionAction | undefined;
      return {
        id: String(row['id']),
        jobId: requestId,
        country: String(request?.['country_code'] ?? ''),
        customerId,
        customerName: SupabaseAdminRepo.nameOf(names, customerId),
        providerId,
        providerName: SupabaseAdminRepo.nameOf(names, providerId),
        reasonKey: String(row['reason_code']),
        status: action === 'reject' ? 'rejected' : (DISPUTE_STATUS[String(row['status'])] ?? 'open'),
        openedAt: SupabaseGateway.asTimestamp(row['created_at']),
        openedById: row['opened_by'] ? String(row['opened_by']) : undefined,
        assignedToAdminId: row['assigned_officer_id'] ? String(row['assigned_officer_id']) : undefined,
        // The gallery reads dispute_evidence_list, which signs each file (getEvidence).
        evidence: [],
        description: row['description'] == null ? undefined : String(row['description']),
        slaDueAt: timestampOrUndefined(row['sla_due_at']),
        customerEvidenceDueAt: timestampOrUndefined(row['customer_evidence_due_at']),
        providerEvidenceDueAt: timestampOrUndefined(row['provider_evidence_due_at']),
        heldAmount: money(payment?.['job_amount_minor'] ?? job?.['agreed_amount_minor'] ?? 0, currency),
        // What was released and kept is the ledger's to say; the case records the decision.
        resolution:
          action && resolutionKey && row['resolved_at']
            ? {
                action,
                jobRefund: money(row['refund_minor'] ?? 0, currency),
                customerRefund: pickResolutionRefund(refunds, requestId, resolutionKey),
                fault: faultOf(row['fault']),
                partyReason:
                  row['resolution_note'] == null ? undefined : String(row['resolution_note']),
                byAdminId: String(row['assigned_officer_id'] ?? ''),
                at: SupabaseGateway.asTimestamp(row['resolved_at']),
              }
            : undefined,
      };
    });
  }
}

// ---------------------------------------------------------------------------
// Support
// ---------------------------------------------------------------------------

const TICKET_COLUMNS =
  'id, user_id, request_id, category, status, priority, assignee_id, created_at, updated_at';
const TICKET_LIMIT = 200;

export class SupabaseSupportRepository extends SupabaseAdminRepo {
  async listTickets(): Promise<SupportTicketAdmin[]> {
    const [waiting, recent] = await Promise.all([
      // Read on its own, so a ticket waiting for us cannot fall off the end of the other list.
      this.gw.rpcRows('ticket_queue', { p_limit: TICKET_LIMIT }),
      this.gw.selectList('support_tickets', TICKET_COLUMNS, {
        orderBy: 'updated_at',
        ascending: false,
        limit: TICKET_LIMIT,
      }),
    ]);
    const rows = [
      ...new Map([...waiting, ...recent].map((row) => [String(row['id']), row])).values(),
    ].slice(0, TICKET_LIMIT);
    return sortTickets(await this.tickets(rows, []));
  }

  async getTicket(ticketId: string): Promise<SupportTicketAdmin> {
    const row = await this.gw.selectSingle(
      'support_tickets',
      TICKET_COLUMNS,
      'id',
      ticketId,
    );
    if (!row) throw new AppError(ErrorCodes.notFound);
    const messages = await this.gw.selectList(
      'ticket_messages',
      'id, ticket_id, author_id, body, internal, created_at',
      { column: 'ticket_id', value: ticketId, orderBy: 'created_at' },
    );
    return (await this.tickets([row], messages))[0]!;
  }

  async assignTicket(ticketId: string, idempotencyKey: string): Promise<SupportTicketAdmin> {
    await this.gw.rpc('update_ticket', {
      p_idempotency_key: idempotencyKey,
      p_ticket_id: ticketId,
      p_assignee_id: await this.selfId(),
    });
    return this.getTicket(ticketId);
  }

  async replyTicket(
    ticketId: string,
    body: string,
    idempotencyKey: string,
  ): Promise<SupportTicketAdmin> {
    await this.gw.rpc('reply_to_ticket', {
      p_idempotency_key: idempotencyKey,
      p_ticket_id: ticketId,
      p_body: body,
      p_internal: false,
    });
    return this.getTicket(ticketId);
  }

  async closeTicket(ticketId: string, idempotencyKey: string): Promise<SupportTicketAdmin> {
    await this.gw.rpc('update_ticket', {
      p_idempotency_key: idempotencyKey,
      p_ticket_id: ticketId,
      p_status: 'closed',
    });
    return this.getTicket(ticketId);
  }

  private async tickets(rows: Row[], messages: Row[]): Promise<SupportTicketAdmin[]> {
    const names = await this.names(rows.map((r) => r['user_id']));
    const profiles = await this.gw.selectList('profiles', 'user_id, country_code', {
      inColumn: 'user_id',
      inValues: rows.map((r) => r['user_id']),
    });
    const countryOf = new Map(profiles.map((p) => [String(p['user_id']), p['country_code']]));
    return rows.map((row) => {
      const userId = String(row['user_id']);
      const priority = Number(row['priority'] ?? 3);
      return {
        id: String(row['id']),
        userId,
        userName: SupabaseAdminRepo.nameOf(names, userId),
        country: String(countryOf.get(userId) ?? ''),
        subject: String(row['category'] ?? '').replace(/_/g, ' '),
        jobId: row['request_id'] ? String(row['request_id']) : undefined,
        status: ticketStatusFromWire(row['status']),
        priority: priority <= 2 ? 'high' : priority === 3 ? 'normal' : 'low',
        assignedToAdminId: row['assignee_id'] ? String(row['assignee_id']) : undefined,
        createdAt: SupabaseGateway.asTimestamp(row['created_at']),
        updatedAt: SupabaseGateway.asTimestamp(row['updated_at']),
        messages: messages
          .filter((m) => String(m['ticket_id']) === String(row['id']))
          .map((m) => ({
            id: String(m['id']),
            author: String(m['author_id']) === userId ? ('customer' as const) : ('agent' as const),
            body: String(m['body'] ?? ''),
            at: SupabaseGateway.asTimestamp(m['created_at']),
          })),
      };
    });
  }
}

// ---------------------------------------------------------------------------
// SOS
// ---------------------------------------------------------------------------

const SOS_COLUMNS =
  'id, request_id, raised_by, point, status, ops_assignee_id, ops_ack_at, escalated_at, resolution_note, resolved_at, created_at';

export class SupabaseSosRepository extends SupabaseAdminRepo {
  async listAlerts(status?: SosAlertAdmin['status']): Promise<SosAlertAdmin[]> {
    const rows = await this.gw.selectList('sos_incidents', SOS_COLUMNS, {
      orderBy: 'created_at',
      ascending: false,
      limit: 100,
    });
    const alerts = await this.alerts(rows);
    return alerts.filter((a) => !status || a.status === status);
  }

  async getAlert(alertId: string): Promise<SosAlertAdmin> {
    const row = await this.gw.selectSingle('sos_incidents', SOS_COLUMNS, 'id', alertId);
    if (!row) throw new AppError(ErrorCodes.notFound);
    return (await this.alerts([row]))[0]!;
  }

  /**
   * Re-reads an incident whenever the ops:sos topic says it changed (ADR-0009). The topic is
   * shared by every country and carries only the id, so an alert outside the caller's countries,
   * or on an errand they are on, reads as no row and is dropped here.
   */
  watchAlerts(
    listener: (alert: SosAlertAdmin) => void,
    onFeed?: (state: FeedState) => void,
  ): Unsubscribe {
    return this.gw.watchBroadcast(
      'ops:sos',
      (payload) => {
        const id = payload['incident_id'];
        if (typeof id !== 'string') return;
        this.getAlert(id)
          .then(listener)
          .catch(() => {});
      },
      onFeed,
    );
  }

  async acknowledge(alertId: string, idempotencyKey: string): Promise<SosAlertAdmin> {
    await this.gw.rpc('update_sos_incident', {
      p_idempotency_key: idempotencyKey,
      p_incident_id: alertId,
      p_status: 'acknowledged',
    });
    return this.getAlert(alertId);
  }

  /** Help is on its way to the person. The alert stays open. */
  async markDispatched(
    alertId: string,
    note: string,
    idempotencyKey: string,
  ): Promise<SosAlertAdmin> {
    await this.gw.rpc('update_sos_incident', {
      p_idempotency_key: idempotencyKey,
      p_incident_id: alertId,
      p_status: 'dispatched',
      p_note: note,
    });
    return this.getAlert(alertId);
  }

  /**
   * Adds a note and leaves the status alone. `update_sos_incident` always sets a status, so this
   * sends the one the alert has when read just before: the one on screen could be stale, and
   * sending it would move an alert a colleague has just marked dispatched back to acknowledged.
   */
  async addNote(alertId: string, note: string, idempotencyKey: string): Promise<SosAlertAdmin> {
    const current = await this.getAlert(alertId);
    if (!sosActions(current.status).addNote) {
      throw new AppError(isOpenSos(current.status) ? ErrorCodes.invalidState : 'ERR_ILLEGAL_TRANSITION');
    }
    await this.gw.rpc('update_sos_incident', {
      p_idempotency_key: idempotencyKey,
      p_incident_id: alertId,
      p_status: current.status,
      p_note: note,
    });
    return this.getAlert(alertId);
  }

  async resolve(alertId: string, note: string, idempotencyKey: string): Promise<SosAlertAdmin> {
    return this.close(alertId, 'resolved', note, idempotencyKey);
  }

  async markFalseAlarm(
    alertId: string,
    note: string,
    idempotencyKey: string,
  ): Promise<SosAlertAdmin> {
    return this.close(alertId, 'false_alarm', note, idempotencyKey);
  }

  /**
   * The raiser's phone number while the alert is open, or null when none is on file. The server
   * writes an audit row before it answers, so every call is a recorded look: call it only on an
   * explicit request, and never keep the answer.
   */
  async contactPhone(alertId: string): Promise<string | null> {
    const phone = await this.gw.rpc('sos_contact_phone', { p_incident_id: alertId });
    return typeof phone === 'string' && phone.trim() !== '' ? phone : null;
  }

  /** Each country's emergency numbers from its pack, by country code. */
  async emergencyNumbers(
    countries: readonly string[],
  ): Promise<Record<string, SosEmergencyNumber[]>> {
    const rows = await this.gw.selectList('countries', 'code, config', {
      inColumn: 'code',
      inValues: [...countries],
    });
    return Object.fromEntries(
      rows.map((r) => [String(r['code']), emergencyNumbersFromConfig(r['config'])]),
    );
  }

  private async close(
    alertId: string,
    status: 'resolved' | 'false_alarm',
    note: string,
    idempotencyKey: string,
  ): Promise<SosAlertAdmin> {
    await this.gw.rpc('update_sos_incident', {
      p_idempotency_key: idempotencyKey,
      p_incident_id: alertId,
      p_status: status,
      p_note: note,
    });
    return this.getAlert(alertId);
  }

  private async alerts(rows: Row[]): Promise<SosAlertAdmin[]> {
    const names = await this.names(rows.map((r) => r['raised_by']));
    const requests = await this.gw.selectList('requests', 'id, customer_id, country_code', {
      inColumn: 'id',
      inValues: rows.map((r) => r['request_id']).filter((id) => id !== null),
    });
    const profiles = await this.gw.selectList('profiles', 'user_id, country_code', {
      inColumn: 'user_id',
      inValues: rows.map((r) => r['raised_by']),
    });
    const requestOf = new Map(requests.map((r) => [String(r['id']), r]));
    const countryOf = new Map(profiles.map((p) => [String(p['user_id']), p['country_code']]));
    return rows.map((row) => {
      const raisedBy = String(row['raised_by']);
      const request = requestOf.get(String(row['request_id']));
      // The alert's own point, which arrives as hex EWKB (audit 2026-12-19b, A.17).
      const located = geoPointFromWire(row['point']);
      const at = SupabaseGateway.asTimestamp(row['created_at']);
      return {
        id: String(row['id']),
        jobId: row['request_id'] ? String(row['request_id']) : '',
        country: String(request?.['country_code'] ?? countryOf.get(raisedBy) ?? ''),
        triggeredBy: request
          ? String(request['customer_id']) === raisedBy
            ? 'customer'
            : 'provider'
          : undefined,
        userName: SupabaseAdminRepo.nameOf(names, raisedBy),
        status: sosStatusFromWire(row['status']),
        triggeredAt: at,
        acknowledgedByAdminId: row['ops_assignee_id'] ? String(row['ops_assignee_id']) : undefined,
        acknowledgedAt: SupabaseGateway.asOptionalTimestamp(row['ops_ack_at']),
        escalatedAt: SupabaseGateway.asOptionalTimestamp(row['escalated_at']),
        resolvedAt: SupabaseGateway.asOptionalTimestamp(row['resolved_at']),
        resolutionNote: row['resolution_note'] ? String(row['resolution_note']) : undefined,
        location: located ? { point: located } : undefined,
      };
    });
  }
}

// ---------------------------------------------------------------------------
// Risk
// ---------------------------------------------------------------------------

export class SupabaseRiskRepository extends SupabaseAdminRepo {
  async listCases(status?: RiskCase['status']): Promise<RiskCase[]> {
    const rows = await this.gw.selectList(
      'fraud_flags',
      'id, subject_kind, subject_id, rule_key, score, status, details, reviewer_id, created_at',
      { orderBy: 'created_at', ascending: false, limit: 200 },
    );
    const cases = await this.cases(rows);
    return cases.filter((c) => !status || c.status === status);
  }

  async getCase(caseId: string): Promise<RiskCase> {
    const row = await this.gw.selectSingle(
      'fraud_flags',
      'id, subject_kind, subject_id, rule_key, score, status, details, reviewer_id, created_at',
      'id',
      caseId,
    );
    if (!row) throw new AppError(ErrorCodes.notFound);
    return (await this.cases([row]))[0]!;
  }

  /** Cleared: reviewed and not fraud. A confirmed flag bans nobody (OD-25). */
  async markReviewed(caseId: string, idempotencyKey: string): Promise<RiskCase> {
    await this.gw.rpc('review_fraud_flag', {
      p_idempotency_key: idempotencyKey,
      p_flag_id: caseId,
      p_confirmed: false,
      p_note: 'Reviewed in the admin console: not fraud.',
    });
    return this.getCase(caseId);
  }

  async escalate(caseId: string, idempotencyKey: string): Promise<RiskCase> {
    await this.gw.rpc('review_fraud_flag', {
      p_idempotency_key: idempotencyKey,
      p_flag_id: caseId,
      p_confirmed: true,
      p_note: 'Confirmed in the admin console for follow-up.',
    });
    return this.getCase(caseId);
  }

  private async cases(rows: Row[]): Promise<RiskCase[]> {
    const users = rows.filter((r) => r['subject_kind'] === 'user').map((r) => r['subject_id']);
    const names = await this.names(users);
    const profiles = await this.gw.selectList('profiles', 'user_id, country_code', {
      inColumn: 'user_id',
      inValues: users,
    });
    const countryOf = new Map(profiles.map((p) => [String(p['user_id']), p['country_code']]));
    return rows.map((row) => {
      const subject = String(row['subject_id']);
      const details = (row['details'] ?? {}) as Row;
      const status = String(row['status']);
      return {
        id: String(row['id']),
        kind: String(row['rule_key']) as RiskCaseKind,
        country: String(countryOf.get(subject) ?? ''),
        subjectUserId: subject,
        subjectName:
          row['subject_kind'] === 'user'
            ? SupabaseAdminRepo.nameOf(names, subject)
            : `${String(row['subject_kind'])} ${subject.slice(0, 8)}…`,
        signals: [
          `score ${String(row['score'])}`,
          ...Object.entries(details).map(([k, v]) => `${k}: ${typeof v === 'object' ? JSON.stringify(v) : String(v)}`),
        ],
        status: status === 'open' ? 'open' : status === 'confirmed' ? 'escalated' : 'reviewed',
        openedAt: SupabaseGateway.asTimestamp(row['created_at']),
        reviewedByAdminId: row['reviewer_id'] ? String(row['reviewer_id']) : undefined,
      };
    });
  }
}
