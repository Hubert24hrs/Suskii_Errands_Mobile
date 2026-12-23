'use client';

// A list of the Reports page, and what to say while there is nothing to show in it.

import { useEffect, type ReactNode } from 'react';
import { useRouter } from 'next/navigation';
import type { UseQueryResult } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import { REPORTS_LIMIT } from '@/lib/userReports';
import { DataTable, type Column } from '@/components/DataTable';
import { StateBlock } from '@/components/StateBlock';
import { errorText, isSessionError } from '../_shared';
import { alertText, plainButton, quiet, strong } from '../meet-safety/parts';

export function Queue<T>({
  query,
  intro,
  columns,
  rows,
  keyOf,
  empty,
  onOpen,
}: {
  query: UseQueryResult<unknown[]>;
  intro: string;
  columns: Column<T>[];
  rows: T[];
  keyOf: (row: T) => string;
  empty: string;
  onOpen: (row: T) => void;
}) {
  const router = useRouter();
  useEffect(() => {
    if (query.error && isSessionError(query.error)) router.replace('/sign-in');
  }, [query.error, router]);

  if (!query.data) {
    return query.isError ? (
      <StateBlock
        variant="error"
        errorMessage={errorText(query.error)}
        retryLabel={dict.common.retry}
        onRetry={() => void query.refetch()}
      />
    ) : (
      <StateBlock variant="loading" />
    );
  }

  return (
    <>
      <div className="flex flex-wrap items-start justify-between gap-md">
        <p className={`max-w-3xl text-body-medium ${quiet}`}>{intro}</p>
        <button
          type="button"
          onClick={() => void query.refetch()}
          disabled={query.isFetching}
          className={plainButton}
        >
          {dict.meetSafety.refresh}
        </button>
      </div>
      {query.isError ? (
        <p role="alert" className={`text-body-medium ${alertText}`}>
          {errorText(query.error)}
        </p>
      ) : null}
      <DataTable
        columns={columns}
        rows={rows}
        keyOf={keyOf}
        emptyTitle={empty}
        onRowClick={onOpen}
      />
      {query.data.length >= REPORTS_LIMIT ? (
        <p className={`text-body-small ${quiet}`}>{dict.meetSafety.limitNote}</p>
      ) : null}
    </>
  );
}

/** What a row is called. The row opens it for a mouse; this does for a keyboard and a reader. */
export function Opener({
  onOpen,
  children,
  chips,
}: {
  onOpen: () => void;
  children: string;
  chips?: ReactNode;
}) {
  return (
    <span className="flex flex-wrap items-center gap-sm">
      <button
        type="button"
        onClick={(event) => {
          event.stopPropagation();
          onOpen();
        }}
        className={`min-h-12 text-left text-label-large underline underline-offset-4 ${strong}`}
      >
        {children}
      </button>
      {chips}
    </span>
  );
}
