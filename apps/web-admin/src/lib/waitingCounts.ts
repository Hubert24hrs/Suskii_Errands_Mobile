// What is waiting for somebody on the staff side: one card per queue on the overview, shown only
// to the roles that can work it. Pure and import-free at runtime (type imports only), so
// `node --test` can load it; the permission matrix is passed in for the same reason.

import type { AdminAction } from '../mocks/repos/permissions';
import type { AdminRole, CountryMetrics, WaitingCounts } from '../mocks/types';
import type { PermissionMatrix } from './access';

export type WaitingQueue =
  | 'reports'
  | 'meetReports'
  | 'tickets'
  | 'idChecks'
  | 'withdrawals'
  | 'payoutsByHand'
  | 'exports';

interface QueueRule {
  queue: WaitingQueue;
  field: keyof WaitingCounts;
  /** Missing when the console has no page for it. */
  href?: string;
  /** Who can work it, as the server decides: a permission, or the roles themselves. */
  who: AdminAction | readonly AdminRole[];
}

const QUEUES: readonly QueueRule[] = [
  {
    // user_report_queue
    queue: 'reports',
    field: 'reportsWaiting',
    href: '/reports',
    who: ['super_admin', 'country_admin', 'support_agent'],
  },
  {
    // admin_meet_report_queue
    queue: 'meetReports',
    field: 'meetReportsWaiting',
    href: '/meet-safety',
    who: ['super_admin', 'meet_moderator'],
  },
  { queue: 'tickets', field: 'ticketsWaiting', href: '/support', who: 'support.manage' },
  { queue: 'idChecks', field: 'kycWaiting', href: '/verification', who: 'verification.review' },
  {
    queue: 'withdrawals',
    field: 'withdrawalsWaiting',
    href: '/payments#withdrawals',
    who: 'payments.approve',
  },
  {
    // staff_manual_payouts
    queue: 'payoutsByHand',
    field: 'payoutsByHandWaiting',
    href: '/payments#by-hand',
    who: 'payments.approve',
  },
  { queue: 'exports', field: 'exportsWaiting', who: ['super_admin'] },
];

export interface WaitingCard {
  queue: WaitingQueue;
  /** Null when the server did not send it. */
  count: number | null;
  href?: string;
}

/**
 * A count as `admin_overview` sends it. Null is "not for you", which is not zero. A count it did
 * not send at all is NaN: the server is older than this console, and the card has to say so,
 * because one that is simply not there looks like a queue with nothing in it.
 */
export function waitingCount(value: unknown): number | undefined {
  if (value === null) return undefined;
  return typeof value === 'number' ? value : Number.NaN;
}

/** The queues these roles can work, each counted over the countries on screen. */
export function waitingCards(
  metrics: readonly CountryMetrics[],
  roles: readonly AdminRole[],
  permissions: PermissionMatrix,
): WaitingCard[] {
  return QUEUES.flatMap(({ queue, field, href, who }) => {
    const allowed = typeof who === 'string' ? permissions[who] : who;
    if (!roles.some((role) => allowed.includes(role))) return [];
    const counts = metrics.map((m) => m[field]).filter((n) => n !== undefined);
    if (counts.length === 0) return [];
    const count = counts.reduce((sum, n) => sum + n, 0);
    return [{ queue, href, count: Number.isNaN(count) ? null : count }];
  });
}
