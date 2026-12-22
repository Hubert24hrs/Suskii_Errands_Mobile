// Who a support ticket is waiting for, and the order the list shows them in. Pure and import-free
// at runtime (type imports only), so `node --test` can load it.

import type { SupportTicketAdmin } from '../mocks/types';

export type TicketStatus = SupportTicketAdmin['status'];

/** `support_ticket_status` as the console shows it: resolved and closed read the same. */
export function ticketStatusFromWire(raw: unknown): TicketStatus {
  switch (raw) {
    case 'open':
    case 'waiting_on_user':
      return raw;
    case 'resolved':
    case 'closed':
      return 'closed';
    default:
      // A status this console does not know is better looked at than missed.
      return 'waiting_on_support';
  }
}

/** The customer is waiting for an answer, whoever the ticket is assigned to (`ticket_queue`). */
export function waitsForStaff(status: TicketStatus): boolean {
  return status === 'open' || status === 'waiting_on_support';
}

export type TicketFilter = 'all' | 'waiting' | 'waiting_on_user' | 'closed';

export const TICKET_FILTERS: readonly TicketFilter[] = [
  'all',
  'waiting',
  'waiting_on_user',
  'closed',
];

export function matchesTicketFilter(status: TicketStatus, filter: TicketFilter): boolean {
  if (filter === 'all') return true;
  return filter === 'waiting' ? waitsForStaff(status) : status === filter;
}

const PRIORITY_RANK: Record<SupportTicketAdmin['priority'], number> = { high: 0, normal: 1, low: 2 };

/**
 * The ones waiting for us first: the most urgent, then the oldest, which is the order `ticket_queue`
 * gives them in. The time of the last change is no measure there, because a customer who writes
 * twice or a colleague who takes the ticket would send it to the back. The rest follow, with the
 * customer before closed, the latest activity first.
 */
export function sortTickets(tickets: readonly SupportTicketAdmin[]): SupportTicketAdmin[] {
  const group = (t: SupportTicketAdmin) =>
    waitsForStaff(t.status) ? 0 : t.status === 'waiting_on_user' ? 1 : 2;
  return [...tickets].sort((a, b) => {
    if (group(a) !== group(b)) return group(a) - group(b);
    if (group(a) !== 0) return b.updatedAt.getTime() - a.updatedAt.getTime();
    return (
      PRIORITY_RANK[a.priority] - PRIORITY_RANK[b.priority] ||
      a.createdAt.getTime() - b.createdAt.getTime()
    );
  });
}
