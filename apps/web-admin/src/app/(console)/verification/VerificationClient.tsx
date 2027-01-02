'use client';

import { useEffect, useMemo, useRef, useState } from 'react';
import { useRouter } from 'next/navigation';
import { useInfiniteQuery, useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import {
  DECIDED_PAGE,
  QUEUE_LIMIT,
  idCaseRows,
  idHalfOf,
  idStepsOf,
  type IdCaseRow,
} from '@/lib/idCase';
import { isSuperAdmin } from '@/lib/access';
import { newIdempotencyKey } from '@/lib/idempotency';
import { isAppError, verificationRepository } from '@/lib/repositories';
import { VERIFICATION_TABS, rowIsOutOfDate, tabOf } from '@/lib/supabase/verificationMappers';
import type { DecidedStep, VerificationKind, VerificationQueueItem } from '@/mocks/types';
import { DataTable, type Column } from '@/components/DataTable';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';
import {
  adminRoles,
  can,
  countryName,
  errorText,
  formatDateTime,
  isSessionError,
  useAdminSession,
} from '../_shared';
import { primaryButton, secondaryButton } from '../_form';
import { NoticeLine, type Notice } from '../meet-safety/Confirm';
import { dangerButton, quiet } from '../meet-safety/parts';
import { DecidedTab, stepName } from './DecidedTab';
import { IdCaseDrawer } from './IdCaseDrawer';
import { ReasonDialog } from './ReasonDialog';
import { refusalText, useIdDesk } from './useIdDesk';
import { VerificationDrawer } from './VerificationDrawer';

const t = dict.verification;
const REJECTION_REASON_KEYS = Object.keys(t.rejectionReasons);

type Tab = VerificationKind | 'decided';
const TABS: readonly Tab[] = [...VERIFICATION_TABS, 'decided'];

function statusChip(status: VerificationQueueItem['status']) {
  const tone =
    status === 'approved'
      ? 'success'
      : status === 'rejected'
        ? 'error'
        : status === 'in_review'
          ? 'warning'
          : 'neutral';
  return <StatusChip label={t.statuses[status]} tone={tone} />;
}

const priorityChip = (priority: VerificationQueueItem['priority']) => (
  <StatusChip label={t.priority[priority]} tone={priority === 'high' ? 'warning' : 'neutral'} />
);

/** What an officer can decide about this person's ID, or what it still waits for. */
function waitingText({ waiting, photoMissing }: IdCaseRow) {
  if (photoMissing) {
    return (
      <span className="flex flex-wrap items-center gap-sm">
        <StatusChip label={t.id.photoMissing[photoMissing]} tone="neutral" />
        <span className={`text-body-small ${quiet}`}>{t.id.waitsForPerson}</span>
      </span>
    );
  }
  return waiting.length === 2 ? t.id.waiting.both : t.id.waiting[waiting[0]];
}

export function VerificationClient() {
  const router = useRouter();
  const queryClient = useQueryClient();
  const sessionQuery = useAdminSession();
  const role = adminRoles(sessionQuery.data);
  const mayReview = role !== undefined && can(role, 'verification.review');
  const mayRead = role !== undefined && can(role, 'verification.read');
  const superAdmin = role !== undefined && isSuperAdmin(role);

  const [tab, setTab] = useState<Tab>('id_document');
  const [notice, setNotice] = useState<Notice | null>(null);
  const [selectedId, setSelectedId] = useState<string | null>(null);
  const [rejectTarget, setRejectTarget] = useState<VerificationQueueItem | null>(null);
  const [actionError, setActionError] = useState<{ text: string; itemId: string } | null>(null);

  // One idempotency key per (action, submission) intent; deleted after success. A step sent
  // again keeps its id, and a key remembered for the earlier one would answer for the new one.
  const intentKeys = useRef<Record<string, string>>({});
  const submission = (item: VerificationQueueItem) => `${item.id}:${item.submittedAt.getTime()}`;
  const keyFor = (name: string) =>
    (intentKeys.current[name] ??= newIdempotencyKey());

  const queueQuery = useQuery({
    queryKey: ['verification', 'queue'],
    queryFn: () => verificationRepository.listQueue(),
    enabled: mayRead,
  });
  // Neither list has a number, a name from an ID or a file in it, so both may be read at any time.
  const decidedQuery = useInfiniteQuery({
    queryKey: ['verification', 'decided'],
    queryFn: ({ pageParam }) => verificationRepository.listDecided(pageParam),
    initialPageParam: undefined as string | undefined,
    getNextPageParam: (last: DecidedStep[]) =>
      last.length < DECIDED_PAGE ? undefined : last[last.length - 1].reviewedAt,
    enabled: mayRead,
  });

  useEffect(() => {
    const ended = [queueQuery.error, decidedQuery.error].some((e) => e && isSessionError(e));
    if (ended) router.replace('/sign-in');
  }, [queueQuery.error, decidedQuery.error, router]);

  const queue = useMemo(() => queueQuery.data ?? [], [queueQuery.data]);
  const decided = useMemo(() => decidedQuery.data?.pages.flat() ?? [], [decidedQuery.data]);
  const people = useMemo(() => idCaseRows(queue, decided), [queue, decided]);

  const refresh = () => {
    void queryClient.invalidateQueries({ queryKey: ['verification'] });
    // Their count on the overview.
    void queryClient.invalidateQueries({ queryKey: ['metrics'] });
  };
  const desk = useIdDesk({ onChanged: refresh, onLeft: setNotice });

  const openPerson = (row: IdCaseRow) => {
    setNotice(null);
    desk.open({
      personId: row.personId,
      personName: row.personName,
      country: row.country,
      steps: row.steps,
      recheck: false,
    });
  };

  const openDecided = (step: DecidedStep, takeBack: boolean) => {
    const half = idHalfOf(step.stepKind);
    if (!half) return;
    setNotice(null);
    desk.open({
      personId: step.personId,
      personName: step.personName ?? dict.common.noName,
      country: step.country,
      steps: idStepsOf(step.personId, queue, decided),
      // Somebody whose other half waits is looked at for that one as well.
      recheck: !people.some((row) => row.personId === step.personId),
      takeBack: takeBack ? { half, reviewedAt: step.reviewedAt } : undefined,
    });
  };

  const openItem = (item: VerificationQueueItem) => {
    setNotice(null);
    setActionError(null);
    setSelectedId(item.id);
    // The drawer reads the queue afresh, and Approve decides the row: keep them the same.
    void queueQuery.refetch();
  };

  const tabLabel = (k: Tab) => {
    const waiting =
      k === 'decided'
        ? 0
        : k === 'id_document'
          ? people.filter((row) => row.waiting.length > 0).length
          : tabOf(queue, k).waiting;
    return waiting > 0 ? `${t.tabs[k]} (${waiting})` : t.tabs[k];
  };

  /** An answer may arrive after the officer has opened somebody else. */
  const closeIfOpen = (itemId: string) => setSelectedId((id) => (id === itemId ? null : id));

  const onMutationError = (e: unknown, itemId: string) => {
    if (isSessionError(e)) {
      router.replace('/sign-in');
      return;
    }
    setActionError({ text: refusalText(e), itemId });
    if (isAppError(e) && rowIsOutOfDate(e.code)) {
      // Nothing is left to decide in the dialog or the drawer, and the sentence is on the page.
      setRejectTarget((target) => (target?.id === itemId ? null : target));
      closeIfOpen(itemId);
      refresh();
    }
  };

  const closeReject = () => {
    setRejectTarget(null);
    setActionError(null);
  };

  const claim = useMutation({
    mutationFn: (itemId: string) =>
      verificationRepository.claim(itemId, keyFor(`claim:${itemId}`)),
    onSuccess: (_item, itemId) => {
      delete intentKeys.current[`claim:${itemId}`];
      setActionError(null);
      refresh();
    },
    onError: onMutationError,
  });

  const approve = useMutation({
    mutationFn: (item: VerificationQueueItem) =>
      verificationRepository.approve(item.id, keyFor(`approve:${submission(item)}`), item),
    onSuccess: (_result, item) => {
      delete intentKeys.current[`approve:${submission(item)}`];
      setActionError(null);
      closeIfOpen(item.id);
      refresh();
    },
    onError: (e, item) => onMutationError(e, item.id),
  });

  const reject = useMutation({
    mutationFn: ({ item, reasonKey }: { item: VerificationQueueItem; reasonKey: string }) =>
      verificationRepository.reject(
        item.id,
        reasonKey,
        keyFor(`reject:${submission(item)}:${reasonKey}`),
        item,
      ),
    onSuccess: (_result, { item, reasonKey }) => {
      delete intentKeys.current[`reject:${submission(item)}:${reasonKey}`];
      setActionError(null);
      setRejectTarget(null);
      closeIfOpen(item.id);
      refresh();
    },
    onError: (e, { item }) => onMutationError(e, item.id),
  });

  const idColumns: Column<IdCaseRow>[] = [
    { key: 'person', label: t.id.columns.person, render: (row) => row.personName },
    { key: 'waiting', label: t.id.columns.waiting, render: waitingText },
    { key: 'country', label: t.columns.country, render: (row) => countryName(row.country) },
    { key: 'sent', label: t.id.columns.sent, render: (row) => formatDateTime(row.submittedAt) },
    { key: 'priority', label: t.columns.priority, render: (row) => priorityChip(row.priority) },
    {
      key: 'actions',
      label: t.columns.actions,
      render: (row) => (
        <div onClick={(e) => e.stopPropagation()}>
          <button type="button" onClick={() => openPerson(row)} className={secondaryButton}>
            {t.openCta}
          </button>
        </div>
      ),
    },
  ];

  const columns: Column<VerificationQueueItem>[] = [
    { key: 'subject', label: t.columns.subject, render: (item) => item.subjectName },
    {
      // One tab can hold more than one step, so the row says which.
      key: 'kind',
      label: t.columns.kind,
      render: (item) => (item.stepKind ? stepName(item.stepKind) : t.tabs[item.kind]),
    },
    { key: 'country', label: t.columns.country, render: (item) => countryName(item.country) },
    {
      key: 'submitted',
      label: t.columns.submitted,
      render: (item) => formatDateTime(item.submittedAt),
    },
    { key: 'priority', label: t.columns.priority, render: (item) => priorityChip(item.priority) },
    { key: 'status', label: t.columns.status, render: (item) => statusChip(item.status) },
    {
      // The list opens what somebody sent. It is decided there, with it on the screen.
      key: 'actions',
      label: t.columns.actions,
      render: (item) => (
        <div onClick={(e) => e.stopPropagation()}>
          <button type="button" onClick={() => openItem(item)} className={secondaryButton}>
            {item.subjectType === 'business' ? t.reviewBusinessCta : t.openCta}
          </button>
        </div>
      ),
    },
  ];

  if (sessionQuery.isPending) {
    return <StateBlock variant="loading" />;
  }
  if (!mayRead) {
    // Defense in depth: the nav hides this module, and the repo re-checks.
    return (
      <StateBlock variant="error" errorMessage={dict.errors.ERR_PERMISSION_DENIED} />
    );
  }

  const list = tab === 'decided' ? decidedQuery : queueQuery;
  const cutOff =
    tab !== 'decided' &&
    tab !== 'business_document' &&
    queue.filter((item) => item.subjectType !== 'business').length >= QUEUE_LIMIT;

  return (
    <div className="flex flex-col gap-xl">
      <h1 className="text-headline-medium text-ink-primary dark:text-ink-dark-primary">
        {t.title}
      </h1>

      <div className="flex flex-wrap gap-sm" role="tablist" aria-label={t.title}>
        {TABS.map((k) => (
          <button
            key={k}
            type="button"
            role="tab"
            aria-selected={tab === k}
            onClick={() => {
              setNotice(null);
              setTab(k);
            }}
            className={`rounded-pill px-lg py-sm text-label-large transition-colors duration-normal ease-standard ${
              tab === k
                ? 'bg-brand-primary text-brand-on-primary'
                : 'border border-outline text-ink-primary hover:bg-surface-muted dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted'
            }`}
          >
            {tabLabel(k)}
          </button>
        ))}
      </div>

      <NoticeLine notice={notice} />

      {actionError && rejectTarget === null && selectedId === null ? (
        <p role="alert" className="text-body-small text-error dark:text-error-dark">
          {actionError.text}
        </p>
      ) : null}

      {list.isPending ? (
        <StateBlock variant="loading" />
      ) : list.isError ? (
        <StateBlock
          variant="error"
          errorMessage={errorText(list.error)}
          retryLabel={dict.common.retry}
          onRetry={() => void list.refetch()}
        />
      ) : tab === 'decided' ? (
        <DecidedTab
          steps={decided}
          hasMore={decidedQuery.hasNextPage}
          loading={decidedQuery.isFetchingNextPage}
          onMore={() => void decidedQuery.fetchNextPage()}
          mayReview={mayReview}
          superAdmin={superAdmin}
          onOpenId={openDecided}
          onTakenBack={(came) => {
            setNotice(came);
            refresh();
          }}
        />
      ) : tab === 'id_document' ? (
        <DataTable
          columns={idColumns}
          rows={people}
          keyOf={(row) => row.personId}
          emptyTitle={dict.common.emptyGeneric}
          onRowClick={openPerson}
        />
      ) : (
        <DataTable
          columns={columns}
          rows={tabOf(queue, tab).rows}
          keyOf={(item) => item.id}
          emptyTitle={dict.common.emptyGeneric}
          onRowClick={openItem}
        />
      )}
      {cutOff ? <p className={`text-body-small ${quiet}`}>{t.limitNote}</p> : null}

      <IdCaseDrawer desk={desk} mayReview={mayReview} superAdmin={superAdmin} />

      {/* Before the reject dialog, so the dialog opened from it sits on top. */}
      <VerificationDrawer
        key={selectedId ?? 'closed'}
        itemId={selectedId}
        onClose={() => setSelectedId(null)}
        actions={(() => {
          const item = queue.find((i) => i.id === selectedId);
          if (!item || !mayReview) return null;
          const refused = actionError?.itemId === item.id && rejectTarget === null && (
            <p role="alert" className="w-full text-body-small text-error dark:text-error-dark">
              {actionError.text}
            </p>
          );
          if (item.status === 'queued') {
            return (
              <div className="flex flex-wrap gap-sm">
                <button
                  type="button"
                  disabled={claim.isPending}
                  onClick={() => claim.mutate(item.id)}
                  className={primaryButton}
                >
                  {t.claimCta}
                </button>
                {refused}
              </div>
            );
          }
          if (item.status !== 'in_review') return null;
          return (
            <div className="flex flex-wrap gap-sm">
              <button
                type="button"
                disabled={approve.isPending}
                onClick={() => approve.mutate(item)}
                className={primaryButton}
              >
                {t.approveCta}
              </button>
              <button
                type="button"
                disabled={reject.isPending}
                onClick={() => {
                  setActionError(null);
                  setRejectTarget(item);
                }}
                className={dangerButton}
              >
                {t.rejectCta}
              </button>
              {refused}
            </div>
          );
        })()}
      />

      <ReasonDialog
        open={rejectTarget !== null}
        title={t.rejectCta}
        reasons={REJECTION_REASON_KEYS}
        confirmLabel={dict.common.confirm}
        busy={reject.isPending}
        error={rejectTarget !== null ? actionError?.text : undefined}
        onConfirm={(reasonKey) => {
          if (rejectTarget) reject.mutate({ item: rejectTarget, reasonKey });
        }}
        onClose={closeReject}
      />
    </div>
  );
}
