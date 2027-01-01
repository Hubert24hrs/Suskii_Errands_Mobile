'use client';

import { useCallback, useEffect, useState } from 'react';
import { useRouter } from 'next/navigation';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import { meetVerificationRepository } from '@/lib/repositories';
import type { MeetVerificationItem } from '@/mocks/types';
import { DataTable, type Column } from '@/components/DataTable';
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
import { MeetVerificationReview, poseLabel } from './MeetVerificationReview';

function countryName(code: string): string {
  return (dict.dashboard.countries as Record<string, string>)[code] ?? code;
}

export function MeetVerificationClient() {
  const router = useRouter();
  const queryClient = useQueryClient();
  const sessionQuery = useAdminSession();
  const roles = adminRoles(sessionQuery.data);
  const mayRead = roles !== undefined && can(roles, 'meetVerification.read');

  const [selected, setSelected] = useState<MeetVerificationItem | null>(null);
  const closeReview = useCallback(() => setSelected(null), []);
  const [notice, setNotice] = useState<{ text: string; ok: boolean } | null>(null);

  // The queue names photos by path only; the pictures themselves are never part of this query.
  const queueQuery = useQuery({
    queryKey: ['meet-verification', 'queue'],
    queryFn: () => meetVerificationRepository.listQueue(),
    enabled: mayRead,
  });

  useEffect(() => {
    if (queueQuery.error && isSessionError(queueQuery.error)) router.replace('/sign-in');
  }, [queueQuery.error, router]);

  const reload = () => {
    void queryClient.invalidateQueries({ queryKey: ['meet-verification'] });
    // Their count, on the overview and in the menu.
    void queryClient.invalidateQueries({ queryKey: ['metrics'] });
  };

  const columns: Column<MeetVerificationItem>[] = [
    {
      key: 'name',
      label: dict.meetVerification.columns.name,
      render: (item) => (
        <span className="flex flex-wrap items-center gap-sm">
          {item.firstName}
          {item.alreadyVerified ? (
            <StatusChip label={dict.meetVerification.alreadyVerified} tone="info" />
          ) : null}
        </span>
      ),
    },
    {
      key: 'country',
      label: dict.meetVerification.columns.country,
      render: (item) => countryName(item.country),
    },
    {
      key: 'submitted',
      label: dict.meetVerification.columns.submitted,
      render: (item) => formatDateTime(item.submittedAt),
    },
    {
      key: 'pose',
      label: dict.meetVerification.columns.pose,
      render: (item) => poseLabel(item.poseKey),
    },
    {
      key: 'photos',
      label: dict.meetVerification.columns.photos,
      render: (item) => String(item.photos.length),
    },
    {
      key: 'attempts',
      label: dict.meetVerification.columns.attempts,
      render: (item) => (
        <StatusChip
          label={String(item.attempts30d)}
          tone={item.attempts30d > 2 ? 'warning' : 'neutral'}
        />
      ),
    },
  ];

  if (sessionQuery.isPending) return <StateBlock variant="loading" />;
  if (!mayRead) {
    // The nav hides this page from other roles, and the server refuses them anyway.
    return <StateBlock variant="error" errorMessage={dict.errors.ERR_PERMISSION_DENIED} />;
  }

  return (
    <div className="flex flex-col gap-xl">
      <div className="flex flex-wrap items-start justify-between gap-md">
        <div className="flex flex-col gap-xs">
          <h1 className="text-headline-medium text-ink-primary dark:text-ink-dark-primary">
            {dict.meetVerification.title}
          </h1>
          <p className="max-w-3xl text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
            {dict.meetVerification.subtitle}
          </p>
        </div>
        <button
          type="button"
          onClick={reload}
          disabled={queueQuery.isFetching}
          className="rounded-md border border-outline px-lg py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted disabled:opacity-50 dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted"
        >
          {dict.meetVerification.refresh}
        </button>
      </div>

      {notice ? (
        <p
          role="status"
          className={`text-body-medium ${
            notice.ok ? 'text-success dark:text-success-dark' : 'text-error dark:text-error-dark'
          }`}
        >
          {notice.text}
        </p>
      ) : null}

      {queueQuery.isPending ? (
        <StateBlock variant="loading" />
      ) : queueQuery.isError ? (
        <StateBlock
          variant="error"
          errorMessage={errorText(queueQuery.error)}
          retryLabel={dict.common.retry}
          onRetry={() => void queueQuery.refetch()}
        />
      ) : (
        <DataTable
          columns={columns}
          rows={queueQuery.data}
          keyOf={(item) => item.id}
          emptyTitle={dict.meetVerification.empty}
          onRowClick={(item) => {
            setNotice(null);
            setSelected(item);
          }}
        />
      )}

      {selected ? (
        <MeetVerificationReview
          // A new attempt starts from nothing: no pictures, no keys, no half-made choice.
          key={selected.id}
          item={selected}
          onClose={closeReview}
          onDecided={(status) => {
            setSelected(null);
            setNotice({
              ok: true,
              text:
                status === 'approved'
                  ? dict.meetVerification.review.approved
                  : dict.meetVerification.review.rejected,
            });
            reload();
          }}
          onGone={(message) => {
            // Somebody else decided it, or it left the caller's scope: say so and reload.
            setSelected(null);
            setNotice({ ok: false, text: message });
            reload();
          }}
        />
      ) : null}
    </div>
  );
}
