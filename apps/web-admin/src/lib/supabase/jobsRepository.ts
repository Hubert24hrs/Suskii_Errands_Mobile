// Jobs as the console sees them: requests and jobs through their tables (RLS
// decides which a role may read: every job for a super admin, and the jobs in
// their countries for support agents, dispute officers and country admins), the
// timeline from job_events (a super admin's, or support's and dispute officers'
// only on a job a ticket or a dispute names), and the route from the trip trail
// (job_trail: a super admin, or a dispute officer on a disputed job).

import { AppError, ErrorCodes } from '@/mocks/errors';
import type { JobSearchFilter, Unsubscribe } from '@/mocks/repositories';
import type {
  GeoPoint,
  JobAdminView,
  JobChatMessage,
  JobParty,
  JobStatus,
  JobTimelineEvent,
  StalledJob,
} from '@/mocks/types';

import { SupabaseAdminRepo, money } from './base';
import { mapChatMessage } from './chatMappers';
import { mapStalledJob } from './financeMappers';
import { SupabaseGateway, type Row } from './gateway';
import { geoPointFromWire } from './geo';

const REQUEST_COLUMNS =
  'id, customer_id, country_code, category_id, description, status, created_at, pickup_point, destination_point';
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const POLL_MS = 15_000;
const CHAT_COLUMNS = 'id, sender_id, type, body, media_path, moderation_status, created_at';
/** The newest ones. A chat this long is rare, and its beginning rarely what a ticket is about. */
const CHAT_LIMIT = 300;
const CHAT_FILE_SECONDS = 600;

function actorOf(kind: unknown): JobTimelineEvent['actor'] {
  switch (kind) {
    case 'customer':
    case 'provider':
    case 'admin':
      return kind;
    case 'worker':
      return 'provider';
    default:
      return 'system';
  }
}

export class SupabaseJobsRepository extends SupabaseAdminRepo {
  async searchJobs(filter?: JobSearchFilter): Promise<JobAdminView[]> {
    const text = filter?.text?.trim() ?? '';
    const requests = await this.gw.selectList('requests', REQUEST_COLUMNS, {
      column: UUID.test(text) ? 'id' : filter?.status ? 'status' : filter?.country ? 'country_code' : undefined,
      value: UUID.test(text) ? text : (filter?.status ?? filter?.country),
      orderBy: 'created_at',
      ascending: false,
      limit: 100,
    });
    const views = await this.views(requests, false);
    const q = UUID.test(text) ? '' : text.toLowerCase();
    return views.filter((job) => {
      if (filter?.status && job.status !== filter.status) return false;
      if (filter?.country && job.country !== filter.country) return false;
      if (filter?.customerId && job.customerId !== filter.customerId) return false;
      if (filter?.providerId && job.providerId !== filter.providerId) return false;
      if (q) {
        const haystack = `${job.id} ${job.title} ${job.customerName} ${job.providerName ?? ''}`;
        if (!haystack.toLowerCase().includes(q)) return false;
      }
      return true;
    });
  }

  /** Paid jobs with no progress for two days, longest first, in the caller's countries. */
  async listStalledJobs(): Promise<StalledJob[]> {
    return (await this.gw.rpcRows('staff_stalled_jobs', { p_limit: 100 })).map(mapStalledJob);
  }

  /**
   * Support asked both sides and the job is moving. It leaves the list, and comes back in two
   * days if its status still has not changed. The note is for staff only.
   */
  async checkStalledJob(requestId: string, note: string, idempotencyKey: string): Promise<void> {
    await this.gw.rpc('staff_check_stalled_job', {
      p_idempotency_key: idempotencyKey,
      p_request_id: requestId,
      p_note: note,
    });
  }

  /**
   * Puts a stalled job under review: a dispute that support opened, which another officer
   * decides. Both sides read the note as its description. Returns the dispute id.
   */
  async openStalledJobReview(
    requestId: string,
    note: string,
    idempotencyKey: string,
  ): Promise<string> {
    const id = await this.gw.rpc('staff_open_dispute', {
      p_idempotency_key: idempotencyKey,
      p_request_id: requestId,
      p_note: note,
    });
    return String(id);
  }

  /**
   * One side's phone number on a job support has to call about, or null when none was ever
   * given. The server records every read, so this is called on a tap and never cached.
   */
  async jobContact(requestId: string, party: JobParty): Promise<string | null> {
    const phone = await this.gw.rpc('staff_job_contact', {
      p_request_id: requestId,
      p_party: party,
    });
    return typeof phone === 'string' && phone !== '' ? phone : null;
  }

  /**
   * What the two sides wrote to each other, oldest first. The server shows it to support once a
   * ticket names the errand (`support_ticket_scope`) and to a dispute officer once it has a dispute
   * (`dispute_scope`). Null when there is no chat, or none this person may read.
   */
  async getChat(job: Pick<JobAdminView, 'id' | 'customerId'>): Promise<JobChatMessage[] | null> {
    const chat = await this.gw.selectSingle('conversations', 'id', 'request_id', job.id);
    if (!chat) return null;
    const rows = await this.gw.selectList('messages', CHAT_COLUMNS, {
      column: 'conversation_id',
      value: chat['id'],
      orderBy: 'created_at',
      ascending: false,
      limit: CHAT_LIMIT,
    });
    const paths = rows.map((r) => r['media_path']).filter((p): p is string => typeof p === 'string');
    // The words are the point: a picture that cannot be signed never keeps them away.
    const urls = await this.gw
      .signedUrls('chat-media', paths, CHAT_FILE_SECONDS)
      .catch(() => new Map<string, string | null>());
    const names = await this.names(rows.map((r) => r['sender_id']));
    return rows.reverse().map((row) => mapChatMessage(row, job.customerId, names, urls));
  }

  async getJob(jobId: string): Promise<JobAdminView> {
    const request = await this.gw.selectSingle('requests', REQUEST_COLUMNS, 'id', jobId);
    if (!request) throw new AppError(ErrorCodes.notFound);
    const [view] = await this.views([request], true);
    return view!;
  }

  /** Re-reads the job on a timer: positions are a courtesy stream, the tables are the truth. */
  watchJob(jobId: string, listener: (job: JobAdminView) => void): Unsubscribe {
    let active = true;
    const load = () =>
      this.getJob(jobId)
        .then((job) => {
          if (active) listener(job);
        })
        .catch(() => {});
    void load();
    const timer = setInterval(() => void load(), POLL_MS);
    return () => {
      active = false;
      clearInterval(timer);
    };
  }

  private async views(requests: Row[], detail: boolean): Promise<JobAdminView[]> {
    const ids = requests.map((r) => r['id']);
    const [jobs, offers] = await Promise.all([
      this.gw.selectList('jobs', 'request_id, provider_id, agreed_amount_minor, currency', {
        inColumn: 'request_id',
        inValues: ids,
      }),
      this.gw.selectList('offers', 'id, request_id', { inColumn: 'request_id', inValues: ids }),
    ]);
    const jobOf = new Map(jobs.map((j) => [String(j['request_id']), j]));
    const names = await this.names([
      ...requests.map((r) => r['customer_id']),
      ...jobs.map((j) => j['provider_id']),
    ]);

    return Promise.all(
      requests.map(async (request) => {
        const id = String(request['id']);
        const job = jobOf.get(id);
        const status = request['status'] as JobStatus;
        const description = String(request['description'] ?? '');
        const view: JobAdminView = {
          id,
          title: description.length > 60 ? `${description.slice(0, 57)}…` : description,
          categoryId: String(request['category_id'] ?? ''),
          country: String(request['country_code'] ?? ''),
          customerId: String(request['customer_id']),
          customerName: SupabaseAdminRepo.nameOf(names, request['customer_id']),
          providerId: job?.['provider_id'] ? String(job['provider_id']) : undefined,
          providerName: job?.['provider_id']
            ? SupabaseAdminRepo.nameOf(names, job['provider_id'])
            : undefined,
          status,
          agreedPrice: job?.['agreed_amount_minor'] != null
            ? money(job['agreed_amount_minor'], job['currency'])
            : undefined,
          offersCount: offers.filter((o) => String(o['request_id']) === id).length,
          createdAt: SupabaseGateway.asTimestamp(request['created_at']),
          timeline: [],
          routePoints: [
            geoPointFromWire(request['pickup_point']),
            geoPointFromWire(request['destination_point']),
          ].filter(
            (p): p is GeoPoint => p !== undefined,
          ),
        };
        if (detail) await this.addDetail(view);
        return view;
      }),
    );
  }

  private async addDetail(view: JobAdminView): Promise<void> {
    const events = await this.gw.selectList('job_events', 'to_status, actor_kind, reason_code, created_at', {
      column: 'request_id',
      value: view.id,
      orderBy: 'created_at',
    });
    view.timeline = [
      { status: 'created', at: view.createdAt, actor: 'customer' },
      ...events.map((e) => ({
        status: e['to_status'] as JobStatus,
        at: SupabaseGateway.asTimestamp(e['created_at']),
        actor: actorOf(e['actor_kind']),
        note: e['reason_code'] ? String(e['reason_code']) : undefined,
      })),
    ];
    // The trail is the most sensitive thing in the schema: a super admin reads it, audited,
    // and anybody else simply gets the two ends of the route.
    try {
      const trail = await this.gw.rpcRows('job_trail', { p_request_id: view.id });
      const points = trail.map((t) => ({ latitude: Number(t['lat']), longitude: Number(t['lng']) }));
      if (points.length > 0) {
        view.routePoints = points;
        if (view.status === 'en_route' || view.status === 'arrived' || view.status === 'in_progress') {
          view.livePosition = points[points.length - 1];
        }
      }
    } catch {
      // Not a super admin, or no trail yet.
    }
  }
}
