// When staff may ask for a phone number, and what a refusal means. Pure and import-free at
// runtime (type imports only), so `node --test` can load it.

import type { JobStatus } from '../mocks/types';

/**
 * Paid and not over: the only jobs `staff_job_contact` can answer for. It narrows them further,
 * to the ones that are stuck or under a chargeback review.
 */
const PAID_AND_OPEN: ReadonlySet<JobStatus> = new Set<JobStatus>([
  'paid_held',
  'assigned',
  'en_route',
  'arrived',
  'in_progress',
  'completed_by_provider',
  'confirmed',
  'settlement_pending',
  'disputed',
]);

export function mayNeedContact(status: JobStatus): boolean {
  return PAID_AND_OPEN.has(status);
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
