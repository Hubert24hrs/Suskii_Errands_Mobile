// Shared helpers for the requests feature (list / new / detail). Pure
// functions only — safe to import from server or client components.

import type { Dictionary } from '@/lib/i18n/en';
import type { HandoverPinKind, JobRequest, JobStatus, ServiceCategory, Urgency } from '@/mocks/types';

export { errorText } from '@/lib/errorText';

type ChipTone = 'neutral' | 'info' | 'success' | 'warning' | 'error';

/**
 * Localized job-status label. The dict does not yet carry every lifecycle
 * state (e.g. negotiating, disputed) — those fall back to the raw key.
 */
export function statusLabel(dict: Dictionary, status: JobStatus): string {
  const table = dict.requests.statuses as Record<string, string>;
  return table[status] ?? status;
}

/**
 * The label a customer sees. Once they confirm, the errand is done for them:
 * settling the provider's earnings is between Suskii and the provider, so the
 * states after confirmation all read as completed (owner, 2026-12-08; the app
 * does the same in customerJobStatusLabel).
 */
export function customerStatusLabel(dict: Dictionary, status: JobStatus): string {
  switch (status) {
    case 'confirmed':
    case 'settlement_pending':
    case 'settled':
    case 'closed':
      return dict.requests.statuses.completed;
    default:
      return statusLabel(dict, status);
  }
}

export function statusTone(status: JobStatus): ChipTone {
  switch (status) {
    case 'published':
    case 'offers_received':
    case 'negotiating':
    case 'paid_held':
    case 'assigned':
    case 'en_route':
    case 'arrived':
    case 'in_progress':
      return 'info';
    case 'agreed':
    case 'payment_pending':
    case 'completed_by_provider':
      return 'warning';
    case 'confirmed':
    case 'settlement_pending':
    case 'settled':
    case 'closed':
      return 'success';
    case 'disputed':
      return 'error';
    default:
      return 'neutral';
  }
}

/** Category display label via dict.categories, falling back to the id. */
export function categoryLabel(
  dict: Dictionary,
  categories: ServiceCategory[],
  categoryId: string,
): string {
  const category = categories.find((c) => c.id === categoryId);
  // The stored name first (20261103120100): it is what an admin edits, and the only name a
  // service added after this release has. The dictionary covers a catalogue without them.
  const stored = category?.displayNames?.[dict.lang] ?? category?.displayNames?.en;
  if (stored) return stored;
  const labelKey = category?.labelKey;
  const table = dict.categories as Record<string, string>;
  return (labelKey ? table[labelKey] : undefined) ?? labelKey ?? categoryId;
}

/** The service's short description in the reader's language, if it has one. */
export function categoryDescription(dict: Dictionary, category: ServiceCategory): string | undefined {
  return category.descriptions?.[dict.lang] ?? category.descriptions?.en;
}

export function urgencyLabel(dict: Dictionary, urgency: Urgency): string {
  const table = dict.requests.detail.urgencyLevels as Record<string, string>;
  return table[urgency] ?? urgency;
}

/** Dates in en-NG, the same format on every screen. */
export function formatDateTime(date: Date): string {
  return new Intl.DateTimeFormat('en-NG', {
    dateStyle: 'medium',
    timeStyle: 'short',
  }).format(date);
}

/**
 * The handover PINs that can still be asked for (`reveal_job_pin`): from the assignment to the end
 * of the work. The pickup PIN is spent once it has started the work.
 */
export function openPins(job: Pick<JobRequest, 'status' | 'destination'>): HandoverPinKind[] {
  const before = job.status === 'assigned' || job.status === 'en_route' || job.status === 'arrived';
  const kinds: HandoverPinKind[] = before ? ['pickup'] : [];
  if (job.destination && (before || job.status === 'in_progress')) kinds.push('delivery');
  return kinds;
}

/** A photo chip label from a stored mock path (file name only). */
export function mediaName(path: string): string {
  const segments = path.split('/');
  return segments[segments.length - 1] || path;
}
