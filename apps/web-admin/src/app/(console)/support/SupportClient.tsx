'use client';

import { useEffect, useRef, useState } from 'react';
import { useRouter } from 'next/navigation';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import { supportRepository } from '@/lib/repositories';
import {
  TICKET_FILTERS,
  matchesTicketFilter,
  type TicketFilter,
  type TicketStatus,
} from '@/lib/supportTickets';
import type { SupportTicketAdmin } from '@/mocks/types';
import { DataTable, type Column } from '@/components/DataTable';
import { FilterBar } from '@/components/FilterBar';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';
import {
  adminRoles,
  can,
  errorText,
  formatDateTime,
  isSessionError,
  useAdminSession,
} from '../_shared';

/** How often the list and an open ticket are read again, so a customer's reply shows by itself. */
export const TICKET_REFRESH_MS = 60_000;

export function ticketStatusChip(status: TicketStatus) {
  const label = dict.support.statuses[status];
  const tone =
    status === 'closed' ? 'neutral' : status === 'waiting_on_user' ? 'info' : 'warning';
  return <StatusChip label={label} tone={tone} />;
}

export function SupportClient() {
  const router = useRouter();
  const queryClient = useQueryClient();
  const sessionQuery = useAdminSession();
  const role = adminRoles(sessionQuery.data);
  const mayRead = role !== undefined && can(role, 'support.read');
  const mayAssign = role !== undefined && can(role, 'support.assign');

  const [search, setSearch] = useState('');
  const [filter, setFilter] = useState<TicketFilter>('all');
  const [assignError, setAssignError] = useState<string | null>(null);
  // One key per assign intent; kept for retries, deleted after success.
  const assignKeys = useRef<Record<string, string>>({});

  const ticketsQuery = useQuery({
    queryKey: ['support', 'list'],
    queryFn: () => supportRepository.listTickets(),
    enabled: mayRead,
    refetchInterval: TICKET_REFRESH_MS,
  });

  useEffect(() => {
    if (ticketsQuery.error && isSessionError(ticketsQuery.error)) router.replace('/sign-in');
  }, [ticketsQuery.error, router]);

  const assign = async (ticketId: string) => {
    const key = (assignKeys.current[ticketId] ??= newIdempotencyKey());
    setAssignError(null);
    try {
      await supportRepository.assignTicket(ticketId, key);
      delete assignKeys.current[ticketId];
      void queryClient.invalidateQueries({ queryKey: ['support'] });
    } catch (e) {
      if (isSessionError(e)) {
        router.replace('/sign-in');
      } else {
        setAssignError(errorText(e));
      }
    }
  };

  const term = search.trim().toLowerCase();
  const rows = (ticketsQuery.data ?? []).filter(
    (t) =>
      matchesTicketFilter(t.status, filter) &&
      (term === '' ||
        t.id.toLowerCase().includes(term) ||
        t.subject.toLowerCase().includes(term) ||
        t.userName.toLowerCase().includes(term)),
  );

  const columns: Column<SupportTicketAdmin>[] = [
    { key: 'id', label: dict.support.columns.id, render: (t) => t.id },
    { key: 'user', label: dict.support.columns.user, render: (t) => t.userName },
    { key: 'subject', label: dict.support.columns.subject, render: (t) => t.subject },
    {
      key: 'status',
      label: dict.support.columns.status,
      render: (t) => ticketStatusChip(t.status),
    },
    {
      key: 'assigned',
      label: dict.support.columns.assigned,
      render: (t) => t.assignedToAdminId ?? dict.support.unassigned,
    },
    {
      key: 'updated',
      label: dict.support.columns.updated,
      render: (t) => formatDateTime(t.updatedAt),
    },
    {
      key: 'actions',
      label: dict.common.actions,
      render: (t) =>
        mayAssign && t.status !== 'closed' ? (
          <button
            type="button"
            onClick={(e) => {
              e.stopPropagation();
              void assign(t.id);
            }}
            className="rounded-md border border-outline px-md py-xs text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted"
          >
            {dict.support.assignToMeCta}
          </button>
        ) : null,
    },
  ];

  if (sessionQuery.isPending) {
    return <StateBlock variant="loading" />;
  }
  if (!mayRead) {
    // Defense in depth: the nav hides this module, and the repo re-checks.
    return <StateBlock variant="error" errorMessage={dict.errors.ERR_PERMISSION_DENIED} />;
  }

  return (
    <div className="flex flex-col gap-xl">
      <h1 className="text-headline-medium text-ink-primary dark:text-ink-dark-primary">
        {dict.support.title}
      </h1>

      <FilterBar
        searchLabel={dict.common.search}
        searchValue={search}
        onSearchChange={setSearch}
      >
        {TICKET_FILTERS.map((f) => (
          <button
            key={f}
            type="button"
            onClick={() => setFilter(f)}
            aria-pressed={filter === f}
            className={`rounded-pill px-md py-xs text-label-large transition-colors duration-normal ease-standard ${
              filter === f
                ? 'bg-brand-primary text-brand-on-primary'
                : 'border border-outline text-ink-secondary hover:bg-surface-muted dark:border-outline-dark dark:text-ink-dark-secondary dark:hover:bg-surface-dark-muted'
            }`}
          >
            {dict.support.filters[f]}
          </button>
        ))}
      </FilterBar>

      {assignError ? (
        <p role="alert" className="text-body-small text-error dark:text-error-dark">
          {assignError}
        </p>
      ) : null}

      {ticketsQuery.isPending ? (
        <StateBlock variant="loading" />
      ) : ticketsQuery.isError ? (
        <StateBlock
          variant="error"
          errorMessage={errorText(ticketsQuery.error)}
          retryLabel={dict.common.retry}
          onRetry={() => void ticketsQuery.refetch()}
        />
      ) : (
        <DataTable
          columns={columns}
          rows={rows}
          keyOf={(t) => t.id}
          emptyTitle={dict.common.emptyGeneric}
          onRowClick={(t) => router.push(`/support/${t.id}`)}
        />
      )}
    </div>
  );
}
