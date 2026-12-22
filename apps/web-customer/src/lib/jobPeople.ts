// Who is on which side of an errand. The server shows an errand to the person who placed it, to
// whoever does it once it is paid (`requests_read_own`), and to the business it was placed for, so
// a list of everything it shows is not yet a list of one's own. Import-free, for `node --test`.

export interface JobPeople {
  customerId: string;
  providerId?: string;
  /** The worker a business gave the job to. For everybody else the provider again, or nobody. */
  workerId?: string;
}

/** Whether `userId` does this job: the offer was theirs, or a business gave it to them. */
export function doesJob(job: JobPeople, userId: string | undefined): boolean {
  return userId !== undefined && (job.providerId === userId || job.workerId === userId);
}

/** Whether `userId` was given this job by the business that took it. The money is the business's. */
export function wasGivenJob(job: JobPeople, userId: string | undefined): boolean {
  return userId !== undefined && job.workerId === userId && job.providerId !== userId;
}

/** Whether `userId` is one of the people on this errand: whoever placed it, or whoever does it. The
 * server takes a ticket and an SOS about an errand from them alone (`is_job_participant`). */
export function isOnErrand(job: JobPeople, userId: string | undefined): boolean {
  return userId !== undefined && (job.customerId === userId || doesJob(job, userId));
}

/** The other side of an errand, as somebody on it reports and blocks them. */
export interface OtherSide {
  /** Who they deal with: the customer, or whoever comes to the door. */
  personId: string;
  /** Whose block closes the conversation on the server: the customer, or the provider who took the
   * job, which is the business when one sent a worker. */
  accountId: string;
}

/** The other side of this errand for `userId`. Nobody while it has no provider, or for somebody who
 * is not on it. Mirrors `otherSideOf` in packages/suskii_domain/lib/src/entities/request.dart. */
export function otherSideOf(job: JobPeople, userId: string | undefined): OtherSide | undefined {
  if (userId === undefined || job.providerId === undefined) return undefined;
  if (job.customerId === userId) {
    return { personId: job.workerId ?? job.providerId, accountId: job.providerId };
  }
  return doesJob(job, userId) ? { personId: job.customerId, accountId: job.customerId } : undefined;
}

/** Who a block of the other side is on, in the order it is set and undone: the worker who came, then
 * the business that sent them. The page goes by the business, so a block that stops half way reads
 * as not done, and trying again does both. */
export function blockedWith(other: OtherSide): string[] {
  return [...new Set([other.personId, other.accountId])];
}

/** Whether this is an errand `userId` ordered. One a colleague placed for their business counts:
 * the server shows it to them for that reason alone. */
export function isOwnErrand(job: JobPeople, userId: string): boolean {
  return job.customerId === userId || !doesJob(job, userId);
}
