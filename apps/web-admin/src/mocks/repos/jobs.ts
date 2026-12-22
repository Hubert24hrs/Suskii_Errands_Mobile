// Jobs repository: search across requests/offers/jobs with the full state
// timeline and approximate route points for the live map. Read-only — the
// console observes jobs, it does not move them through the state machine.

import { AppError, ErrorCodes } from '../errors';
import type {
  AdminUser,
  JobAdminView,
  JobChatMessage,
  JobParty,
  JobStatus,
  StalledJob,
} from '../types';
import { MockRepo, type Unsubscribe } from './base';
import { PERMISSIONS, type AdminAction } from './permissions';

// What private.stalled_paid_jobs looks for (ADR-0056): a paid job that is not done, with neither
// a status change nor a support check for two days.
const STALLED_STATUSES: JobStatus[] = ['paid_held', 'assigned', 'en_route', 'arrived', 'in_progress'];
const STALLED_AFTER_MS = 48 * 3_600_000;

export interface JobSearchFilter {
  text?: string;
  status?: JobStatus;
  country?: string;
  customerId?: string;
  providerId?: string;
}

export class MockJobsRepository extends MockRepo {
  /** When support last said a job was moving; the check restarts its clock. */
  private readonly checked = new Map<string, Date>();

  private stalledFor(admin: AdminUser): StalledJob[] {
    const now = this.now().getTime();
    return Object.values(this.db.jobs)
      .filter((job) => STALLED_STATUSES.includes(job.status) && this.inScope(admin, job.country))
      .map((job) => {
        const changed = Math.max(job.createdAt.getTime(), ...job.timeline.map((e) => e.at.getTime()));
        const checkedAt = this.checked.get(job.id);
        return { job, since: Math.max(changed, checkedAt?.getTime() ?? 0), checkedAt };
      })
      .filter(({ since }) => now - since >= STALLED_AFTER_MS)
      .sort((a, b) => a.since - b.since)
      .map(({ job, since, checkedAt }) => ({
        requestId: job.id,
        status: job.status,
        country: job.country,
        stalledSince: new Date(since),
        hoursStalled: Math.floor((now - since) / 3_600_000),
        lastCheckedAt: checkedAt,
      }));
  }

  /** The job, if the admin may act on it: in their countries, and not one of its parties. */
  private jobToAct(admin: AdminUser, requestId: string): JobAdminView {
    const job = this.db.jobs[requestId];
    if (!job || !this.inScope(admin, job.country)) throw new AppError('ERR_JOB_NOT_FOUND');
    if (admin.id === job.customerId || admin.id === job.providerId) {
      throw new AppError(ErrorCodes.permissionDenied);
    }
    return job;
  }

  async listStalledJobs(): Promise<StalledJob[]> {
    await this.gate();
    return this.stalledFor(this.requirePermission('jobs.stalled'));
  }

  async checkStalledJob(requestId: string, note: string, idempotencyKey: string): Promise<void> {
    await this.gate();
    const admin = this.requirePermission('jobs.stalled');
    const text = note.trim();
    if (text === '' || text.length > 500) throw new AppError(ErrorCodes.invalidArgument);
    return this.idempotent('staff_check_stalled_job', idempotencyKey, requestId, () => {
      const job = this.jobToAct(admin, requestId);
      if (!STALLED_STATUSES.includes(job.status)) throw new AppError('ERR_ILLEGAL_TRANSITION');
      this.checked.set(job.id, this.now());
      this.audit('stalled_job.checked', `job/${job.id}`);
    });
  }

  async openStalledJobReview(
    requestId: string,
    note: string,
    idempotencyKey: string,
  ): Promise<string> {
    await this.gate();
    const admin = this.requirePermission('jobs.stalled');
    const text = note.trim();
    if (text === '' || text.length > 2000) throw new AppError(ErrorCodes.invalidArgument);
    return this.idempotent('staff_open_dispute', idempotencyKey, requestId, () => {
      const job = this.jobToAct(admin, requestId);
      if (!this.stalledFor(admin).some((s) => s.requestId === requestId)) {
        throw new AppError('ERR_ILLEGAL_TRANSITION');
      }
      const open = Object.values(this.db.disputes).some(
        (d) => d.jobId === requestId && (d.status === 'open' || d.status === 'in_review'),
      );
      if (open) throw new AppError('ERR_DISPUTE_ALREADY_OPEN');
      const now = this.now();
      const id = `disp-${globalThis.crypto.randomUUID().slice(0, 8)}`;
      this.db.disputes[id] = {
        id,
        jobId: job.id,
        country: job.country,
        customerId: job.customerId,
        customerName: job.customerName,
        providerId: job.providerId ?? '',
        providerName: job.providerName ?? '',
        reasonKey: 'stalled_job',
        status: 'open',
        openedAt: now,
        openedById: admin.id,
        evidence: [],
        heldAmount: job.agreedPrice ?? { amountMinor: 0, currency: 'NGN' },
        description: text,
        slaDueAt: new Date(now.getTime() + 72 * 3_600_000),
      };
      // A new object rather than an edit in place, so the jobs table on the same page re-renders.
      this.db.jobs[job.id] = {
        ...job,
        status: 'disputed',
        timeline: [...job.timeline, { status: 'disputed', actor: 'admin', at: now }],
      };
      this.audit('dispute.opened_by_staff', `dispute/${id}`);
      return id;
    });
  }

  /** staff_job_contact's checks, and the audit row before the answer. */
  async jobContact(requestId: string, party: JobParty): Promise<string | null> {
    await this.gate();
    const admin = this.requirePermission('jobs.contact');
    const job = this.jobToAct(admin, requestId);
    if (!this.stalledFor(admin).some((s) => s.requestId === requestId)) {
      throw new AppError('ERR_ILLEGAL_TRANSITION');
    }
    this.audit('job.contact_phone_read', `job/${job.id}/${party}`);
    const person =
      party === 'customer' ? this.db.users[job.customerId] : this.db.providers[job.providerId ?? ''];
    return person?.phone ?? null;
  }

  /** As the server: support needs a ticket that names the errand, a dispute officer a dispute. */
  async getChat(job: Pick<JobAdminView, 'id' | 'customerId'>): Promise<JobChatMessage[] | null> {
    await this.gate();
    const admin = this.requirePermission('jobs.read');
    const may = (action: AdminAction) => PERMISSIONS[action].includes(admin.role);
    const named =
      (may('support.read') && Object.values(this.db.tickets).some((t) => t.jobId === job.id)) ||
      (may('disputes.read') && Object.values(this.db.disputes).some((d) => d.jobId === job.id));
    return named ? (this.db.jobChats[job.id] ?? null) : null;
  }

  async searchJobs(filter?: JobSearchFilter): Promise<JobAdminView[]> {
    await this.gate();
    this.requirePermission('jobs.read');
    return Object.values(this.db.jobs).filter((job) => {
      if (filter?.status && job.status !== filter.status) return false;
      if (filter?.country && job.country !== filter.country) return false;
      if (filter?.customerId && job.customerId !== filter.customerId) return false;
      if (filter?.providerId && job.providerId !== filter.providerId) return false;
      if (filter?.text) {
        const q = filter.text.toLowerCase();
        const haystack = `${job.id} ${job.title} ${job.customerName} ${job.providerName ?? ''}`.toLowerCase();
        if (!haystack.includes(q)) return false;
      }
      return true;
    });
  }

  /** Full detail: timeline events + route points + live position. */
  async getJob(jobId: string): Promise<JobAdminView> {
    await this.gate();
    this.requirePermission('jobs.read');
    const job = this.db.jobs[jobId];
    if (!job) throw new AppError(ErrorCodes.unknown);
    return job;
  }

  /**
   * Live-map subscription: emits the job at once, then again whenever an SOS
   * alert changes. Positions do not move in this mock layer.
   */
  watchJob(jobId: string, listener: (job: JobAdminView) => void): Unsubscribe {
    this.requirePermission('jobs.read');
    const job = this.db.jobs[jobId];
    if (!job) throw new AppError(ErrorCodes.unknown);
    listener(job);
    return this.db.sosEvents.subscribe(() => {
      const current = this.db.jobs[jobId];
      if (current) listener(current);
    });
  }
}
