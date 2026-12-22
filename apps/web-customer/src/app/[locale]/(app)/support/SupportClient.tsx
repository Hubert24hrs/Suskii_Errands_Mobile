'use client';

import { useEffect, useState } from 'react';
import Link from 'next/link';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { errorText } from '@/lib/errorText';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { supportRepository } from '@/lib/repositories';
import type { SupportTicket, SupportTicketStatus } from '@/mocks/types';
import { NewTicketModal } from '@/components/NewTicketModal';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';

type ChipTone = 'neutral' | 'info' | 'success' | 'warning' | 'error';

export function statusLabel(dict: Dictionary, status: SupportTicketStatus): string {
  const table = dict.support.statuses as Record<string, string>;
  return table[status] ?? status;
}

export function statusTone(status: SupportTicketStatus): ChipTone {
  switch (status) {
    case 'open':
      return 'info';
    case 'awaiting_user':
      return 'warning';
    case 'awaiting_support':
      return 'info';
    case 'resolved':
      return 'success';
    case 'closed':
      return 'neutral';
  }
}

/** Dates in en-NG, the same format on every screen. */
export function formatDateTime(date: Date): string {
  return new Intl.DateTimeFormat('en-NG', {
    dateStyle: 'medium',
    timeStyle: 'short',
  }).format(date);
}

/** Last activity on a ticket (latest message, else creation). */
function updatedAt(ticket: SupportTicket): Date {
  return ticket.messages[ticket.messages.length - 1]?.createdAt ?? ticket.createdAt;
}

function TicketRow({
  ticket,
  locale,
  dict,
}: {
  ticket: SupportTicket;
  locale: Locale;
  dict: Dictionary;
}) {
  return (
    <Link
      href={`/${locale}/support/${ticket.id}`}
      className="block rounded-lg border border-outline bg-surface-raised p-xl transition-colors duration-normal ease-standard hover:border-brand-primary dark:border-outline-dark dark:bg-surface-dark-raised dark:hover:border-brand-secondary"
    >
      <div className="flex flex-wrap items-center justify-between gap-md">
        <p className="text-title-large text-ink-primary dark:text-ink-dark-primary">
          {ticket.subject}
        </p>
        <StatusChip label={statusLabel(dict, ticket.status)} tone={statusTone(ticket.status)} />
      </div>
      <p className="mt-sm text-body-small text-ink-secondary dark:text-ink-dark-secondary">
        {formatDateTime(updatedAt(ticket))}
      </p>
    </Link>
  );
}

export function SupportClient({ locale, dict }: { locale: Locale; dict: Dictionary }) {
  const queryClient = useQueryClient();
  const query = useQuery({
    queryKey: ['support', 'tickets'],
    queryFn: () => supportRepository.getTickets(),
  });
  // Live updates: AI triage replies and status flips arrive via watchTickets.
  useEffect(
    () =>
      supportRepository.watchTickets((tickets) => {
        queryClient.setQueryData(['support', 'tickets'], tickets);
      }),
    [queryClient],
  );

  const [modalOpen, setModalOpen] = useState(false);

  return (
    <div className="mx-auto w-full max-w-5xl px-lg py-xxxl">
      <div className="flex flex-wrap items-center justify-between gap-md">
        <h1 className="text-headline-medium text-ink-primary dark:text-ink-dark-primary">
          {dict.support.title}
        </h1>
        <button
          type="button"
          onClick={() => setModalOpen(true)}
          className="rounded-md bg-brand-primary px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong"
        >
          {dict.support.newTicketCta}
        </button>
      </div>

      <div className="mt-xxl">
        {query.isPending ? (
          <StateBlock variant="loading" />
        ) : query.isLoadingError ? (
          <StateBlock
            variant="error"
            errorMessage={errorText(dict, query.error)}
            retryLabel={dict.common.retry}
            onRetry={() => void query.refetch()}
          />
        ) : (query.data ?? []).length === 0 ? (
          <StateBlock variant="empty" emptyTitle={dict.support.empty} />
        ) : (
          <ul className="flex flex-col gap-lg">
            {(query.data ?? []).map((ticket) => (
              <li key={ticket.id}>
                <TicketRow ticket={ticket} locale={locale} dict={dict} />
              </li>
            ))}
          </ul>
        )}
      </div>

      {modalOpen ? (
        <NewTicketModal locale={locale} dict={dict} onClose={() => setModalOpen(false)} />
      ) : null}
    </div>
  );
}
