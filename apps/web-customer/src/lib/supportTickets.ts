import type { QueryClient } from '@tanstack/react-query';
import type { SupportTicket } from '@/mocks/types';

/** The longest subject and message the server takes (`open_ticket`, `ticket_messages`). */
export const SUBJECT_MAX = 120;
export const MESSAGE_MAX = 4000;

/** Puts a ticket the server just handed back into the list both support pages read: the list's
 * own next look is up to half a minute away. */
export function keepTicket(queryClient: QueryClient, ticket: SupportTicket): void {
  queryClient.setQueryData<SupportTicket[]>(['support', 'tickets'], (tickets = []) =>
    tickets.some((t) => t.id === ticket.id)
      ? tickets.map((t) => (t.id === ticket.id ? ticket : t))
      : [ticket, ...tickets],
  );
}
