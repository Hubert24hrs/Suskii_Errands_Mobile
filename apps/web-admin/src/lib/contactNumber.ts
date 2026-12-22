// When staff may ask for a phone number, and what a refusal means. Pure and import-free at
// runtime (type imports only), so `node --test` can load it.

import type { JobStatus } from '../mocks/types';

/** What only a paid job can be. */
const PAID: ReadonlySet<JobStatus> = new Set<JobStatus>([
  'paid_held',
  'assigned',
  'en_route',
  'arrived',
  'in_progress',
  'completed_by_provider',
  'confirmed',
  'settlement_pending',
  'settled',
  'disputed',
  'refunded',
]);

/**
 * Whether to offer the two numbers. `staff_job_contact` answers for a job that is stuck and for one
 * under a chargeback review, and a bank can take a payment back long after the job is over. Only
 * the server knows of a review, so every job that may have been paid has the buttons and a refusal
 * says why. A cancelled or closed job may have been paid when somebody had taken it.
 */
export function mayNeedContact(job: { status: JobStatus; providerId?: string }): boolean {
  if (job.status === 'cancelled' || job.status === 'closed') return job.providerId !== undefined;
  return PAID.has(job.status);
}

export interface ContactRefusal {
  /** Which of the page's own sentences to use; without one, the error's usual words. */
  words?: 'refused' | 'closed';
  /** Asking again could work. */
  retry: boolean;
  /** What is on screen no longer matches the server. */
  stale: boolean;
}

export function contactRefusal(code: string | undefined): ContactRefusal {
  switch (code) {
    case 'ERR_PERMISSION_DENIED':
      return { words: 'refused', retry: false, stale: false };
    case 'ERR_ILLEGAL_TRANSITION':
      return { words: 'closed', retry: false, stale: true };
    case 'ERR_SOS_NOT_FOUND':
    case 'ERR_JOB_NOT_FOUND':
      return { retry: false, stale: true };
    default:
      return { retry: true, stale: false };
  }
}
