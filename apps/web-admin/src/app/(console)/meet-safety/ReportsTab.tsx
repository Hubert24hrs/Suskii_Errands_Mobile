'use client';

import { useEffect } from 'react';
import { useRouter } from 'next/navigation';
import { useQuery } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import { QUEUE_LIMIT, dueText, isUrgent, sortReports } from '@/lib/meetSafety';
import { meetSafetyRepository } from '@/lib/repositories';
import type { MeetReportItem, MeetReportStatus } from '@/mocks/types';
import { DataTable, type Column } from '@/components/DataTable';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';
import { errorText, formatDateTime, isSessionError } from '../_shared';
import {
  OriginChip,
  alertText,
  plainButton,
  quiet,
  retryLost,
  strong,
  useServerNow,
} from './parts';
import { outcomeWord, reasonWord, staffWord, subjectWord } from './words';

const t = dict.meetSafety;

export type ReportFilter = keyof typeof t.filters;
const FILTERS: readonly ReportFilter[] = ['open', 'reviewing', 'escalated', 'closed'];

const STATUSES: Record<ReportFilter, readonly MeetReportStatus[]> = {
  open: ['open'],
  reviewing: ['reviewing'],
  escalated: ['escalated'],
  closed: ['actioned', 'dismissed'],
};

function useReports(filter: ReportFilter, shown: boolean) {
  return useQuery({
    queryKey: ['meet-safety', 'reports', filter],
    queryFn: async () => {
      const lists = await Promise.all(
        STATUSES[filter].map((status) => meetSafetyRepository.listReports(status)),
      );
      return {
        reports: sortReports(lists.flat(), filter === 'closed'),
        cut: lists.some((list) => list.length >= QUEUE_LIMIT),
      };
    },
    // The three queues are read once for their counts. Every read is written to the audit log, so
    // only the one on the screen is read again each minute, and what is closed only on asking.
    enabled: shown || filter !== 'closed',
    refetchInterval: shown && filter !== 'closed' ? 60_000 : false,
    refetchOnWindowFocus: shown,
    retry: retryLost,
  });
}

export function ReportsTab({
  filter,
  viewerId,
  onFilter,
  onOpen,
}: {
  filter: ReportFilter;
  viewerId: string;
  onFilter: (filter: ReportFilter) => void;
  onOpen: (reportId: string) => void;
}) {
  const router = useRouter();
  const now = useServerNow();
  const queries = {
    open: useReports('open', filter === 'open'),
    reviewing: useReports('reviewing', filter === 'reviewing'),
    escalated: useReports('escalated', filter === 'escalated'),
    closed: useReports('closed', filter === 'closed'),
  };
  const query = queries[filter];
  const closed = filter === 'closed';

  useEffect(() => {
    if (query.error && isSessionError(query.error)) router.replace('/sign-in');
  }, [query.error, router]);

  const columns: Column<MeetReportItem>[] = [
    {
      key: 'reason',
      label: t.columns.reason,
      render: (report) => (
        <span className="flex flex-wrap items-center gap-sm">
          {/* The row opens it for a mouse; this is the same thing for a keyboard and a reader. */}
          <button
            type="button"
            onClick={(event) => {
              event.stopPropagation();
              onOpen(report.id);
            }}
            className={`min-h-12 text-left text-label-large underline underline-offset-4 ${strong}`}
          >
            {reasonWord(report.reason)}
          </button>
          {isUrgent(report.reason) ? <StatusChip label={t.urgent} tone="error" /> : null}
          {report.held && !closed ? <StatusChip label={t.held} tone="info" /> : null}
          <OriginChip report={report} />
        </span>
      ),
    },
    {
      key: 'subject',
      label: t.columns.subject,
      render: (report) => subjectWord(report.subjectKind),
    },
    ...(closed
      ? [
          {
            key: 'outcome',
            label: t.columns.outcome,
            render: (report: MeetReportItem) => outcomeWord(report.outcome ?? report.status),
          },
          {
            key: 'closed',
            label: t.columns.closed,
            render: (report: MeetReportItem) =>
              report.resolvedAt ? formatDateTime(report.resolvedAt) : '',
          },
        ]
      : [
          {
            key: 'due',
            label: t.columns.due,
            render: (report: MeetReportItem) => {
              const due = dueText(report.dueAt, now, t.due);
              return <span className={due.overdue ? alertText : undefined}>{due.text}</span>;
            },
          },
          {
            key: 'received',
            label: t.columns.received,
            render: (report: MeetReportItem) => formatDateTime(report.createdAt),
          },
          ...(filter === 'open'
            ? []
            : [
                {
                  key: 'taken',
                  label: t.columns.taken,
                  render: ({ taken }: MeetReportItem) =>
                    taken ? staffWord(taken.accountId, taken.name, viewerId) : '',
                },
              ]),
        ]),
  ];

  return (
    <>
      <div className="flex flex-wrap items-center justify-between gap-md">
        <div role="group" aria-label={t.filterLabel} className="flex flex-wrap gap-sm">
          {FILTERS.map((id) => {
            const list = queries[id].data?.reports;
            return (
              <button
                key={id}
                type="button"
                aria-pressed={filter === id}
                onClick={() => onFilter(id)}
                className={`min-h-12 rounded-pill border px-lg text-label-large transition-colors duration-normal ease-standard ${
                  filter === id
                    ? 'border-brand-primary bg-brand-primary text-brand-on-primary'
                    : 'border-outline-strong text-ink-primary hover:bg-surface-muted dark:border-outline-strong-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted'
                }`}
              >
                {t.filters[id]}
                {id !== 'closed' && list ? ` (${list.length})` : null}
              </button>
            );
          })}
        </div>
        <button
          type="button"
          onClick={() => void query.refetch()}
          disabled={query.isFetching}
          className={plainButton}
        >
          {t.refresh}
        </button>
      </div>

      {query.data ? (
        <>
          {query.isError ? (
            <p role="alert" className={`text-body-medium ${alertText}`}>
              {errorText(query.error)}
            </p>
          ) : null}
          <DataTable
            columns={columns}
            rows={query.data.reports}
            keyOf={(report) => report.id}
            emptyTitle={t.empty[filter]}
            onRowClick={(report) => onOpen(report.id)}
          />
          {query.data.cut ? (
            <p className={`text-body-small ${quiet}`}>{t.limitNote}</p>
          ) : null}
        </>
      ) : query.isError ? (
        <StateBlock
          variant="error"
          errorMessage={errorText(query.error)}
          retryLabel={dict.common.retry}
          onRetry={() => void query.refetch()}
        />
      ) : (
        <StateBlock variant="loading" />
      )}
    </>
  );
}
